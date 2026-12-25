#!/usr/bin/env bash
# test-gate-b3-java.sh [--mutate] -- the B3 gate, under javac (NWP-20261211-10; docs/product-decisions.md 2026-11-20,
# "the gate is redesigned as B3 (a side clock), with Gate settings in two cards ...").
#
# WHY THIS IS COMMITTED. The chooser does not compile off the build host, so the B3 gate holds only if a test holds it.
# GateClock, GateFonts, GateTroubleSheet and GatePalette are compiled here with PopupSheet, the Android stubs in
# core/chooser/tests/gate-b3/stubs and core/chooser/tests/gate-b3/GateB3Cases.java (the clock's formats, the Trouble
# sheet's words and order, the thirteen B3 roles and their contrast, the fonts' choice and fallback). The PINS (comments
# stripped) hold the wiring in ChooserActivity the cases cannot see:
#   K1 three TextClocks (hours, minutes, date), each from GateClock, in buildGateClock (four from NWP-20261220-23,
#      which split the date into two lines, until option B, NWP-20261202-46, made it one); onCreate calls buildGateClock
#      once; no other TextClock;
#   K2 buildGateClock and GateClock name no field, no resumeName, no subTitle and no daemon call (blind login);
#   T1 troubleLink is in lockGateForm's list; T2 enterResumeMode hides it, exitResumeMode shows it;
#   T3 forgotLink and restoreDeviceLink are gone; T4 the link opens openTroubleSheet, whose picker runs the recover
#      screen on FORGOT_INDEX and pickRestoreDevice on RESTORE_INDEX;
#   O1 onCreate creates ownerGlyph once, with its description and click, and puts it in the gate shade's row after the
#      sun/moon (NWP-20261224-07; it was the top bar);
#   C1 option B (NWP-20261202-46): the hours, the minutes and the date are the block's own children in that order, and
#      no row or column between them; GateClock.sizes is called once, with the screen's width, its height and what one
#      sp of the digits measures in dp, and never the font scale (NWP-20270106-07); the block's top padding, the
#      minutes' one margin (a pull up under the hour) and the date's margin come from it;
#   C2 the date is the clock block's last child, and onCreate adds subTitle to the block after it, once;
#   C3 clockDigits and clockDateLine take their sizes from GateClock.sizes, in sp; outside the one measure
#      ChooserActivity reads none of GateClock's reference sizes; and neither ChooserActivity nor GateClock names a
#      GAP_SP (the cases hold the numbers: 120sp, the line 0.9 of it, the minutes' pull 0.192 of it, no gap constant;
#      C-CLOCK-EVEN, C-CLOCK-DOUBLE and C-CLOCK-DATETOP hold the spacing from GateClock's font model, and C-CLOCK-FONT
#      reads that model's numbers from the fonts in core/chooser/res/font, docs/product-decisions.md 2026-12-03 item 4;
#      C-CLOCK-REF, -SCALE, -CAP, -SHORT, -FLOOR and -JUNK hold GateClock.sizes, 2026-12-22);
#   E1 onCreate calls emergencyLink() once, recolours it dangerText and adds it to the bottom line;
#   E2 Emergency call is WRAP/WRAP, at least 48dp tall and wide, single-line, never ellipsized, never resized by the
#      gate, and the bottom line's last child (NWP-20261220-23);
#   E3 the footnote keeps its full text and weight 1, and nothing makes it single-line, line-capped or ellipsized;
#   B3-EMERGENCY-RESUME footerView is the footnote TextView, Emergency call is its sibling, enterResumeMode hides only
#      footerView of the two;
#   FIT (NWP-20270101-18; GateFit.java is compiled with the cases, C-FIT*): linkRow and bottomRow are FitRows; FitRow's
#      onMeasure asks GateFit.stacks once and sets VERTICAL or HORIZONTAL in place (no setLayoutParams, no
#      requestLayout); the gate frame holds a column of gateScroll (height 0, weight 1) then bottomRow, so Emergency
#      call is on screen without a scroll, and gateRoot no longer holds bottomRow;
#   B3-SCREENOFF-TROUBLE / B3-SCREENOFF-RESTORE closeScreenOffSurfaces dismisses and clears troubleSheet / restorePicker,
#      and pickRestoreDevice keeps its list in restorePicker;
#   B3-RESTORE-GENERATION closeScreenOffSurfaces counts gateSurfaceGen first, unconditionally, and nothing else does;
#      pickRestoreDevice reads it before its worker starts and returns first thing in its UI callback on a change;
#   B3-TOUCH the shade's four controls are 44dp views (shadeCell, centred in the disc), the sun/moon with 8dp padding and no margin, and
#      LookGlyphView draws inside its padding (so the whole 44dp target takes a tap and the glyph stays 19dp);
#   NWP-20261224-07 (docs/product-decisions.md 2026-12-03, the gate shade; GateShade.java is compiled with the cases,
#   C-SHADE-*):
#   SHADE-TOPBAR the top bar adds only the spore and the wordmark, keeps CENTER_VERTICAL and sets the 58dp minimum (the
#      height the 44dp row gave it, so nothing below moves);
#   SHADE-ROUND each of the four is a round button: shadeCell centres the 44dp control in a 56dp disc drawn as an OVAL
#      in palette roles (chipBg, a chipLn ring), and the cell holds the disc, never the bare control (RF-001);
#   SHADE-ORDER the shade's row adds the four cells once, in the decided order: look, owner, help, gear; the shade
#      builder adds the row; the time is GateShade.time and the date GateClock.date;
#   SHADE-ROUTE each control keeps today's handler, closing the shade first (Help through showGateHelp's first line);
#   SHADE-OPEN the handle's tap (openGateShade) and GateFrame's swipe (GateShade.opensOnSwipe) both start from
#      prepareGateShade, whose first line asks GateShade.mayOpen(gateFormLocked); only it shows the shade; lockGateForm
#      records the lock;
#   SHADE-CLOSE lockGateForm(true), closeScreenOffSurfaces (after gateSurfaceGen++) and a tap outside the panel close
#      the shade; closing runs no route;
#   NWP-20261225-13 (the shade follows the finger; C-SHADE-DRAG and C-SHADE-SETTLE hold GateShade.dragFraction and
#   settlesOpen; C-SHADE-LOCKDRAG and C-SHADE-LOCKRELEASE the lock between DOWN and the drag, closesOnSwipe and
#   releaseOpens; C-SHADE-RESUME a drag that takes the panel mid-animation, dragTranslation):
#   SHADE-DRAG GateFrame's gate side starts a drag where opensOnSwipe holds and prepareGateShade allows it, and never
#      calls openGateShade; the shade's side starts one on a swipe up only through GateShade.closesOnSwipe with
#      gateFormLocked (a locked form never cancels its close, RF-001); both record startTy, the panel's translationY
#      when the drag takes it, and each move sets translationY by GateShade.dragTranslation(startTy, dy, h) (a drag
#      that interrupts an animation never jumps, RF-002) and the scrim's alpha from dragFraction; a stale drag moves
#      nothing; its top edge band is dp(GateShade.EDGE_DP), never a literal (NWP-20261206-28: C-SHADE-EDGE holds 96 dp,
#      after a 32 dp band did not open the shade from the top on lynx 2026120603 and 96 dp did on 2026120604);
#   SHADE-SETTLE the UP branch settles by GateShade.releaseOpens(gateFormLocked, ...) with the VelocityTracker's velocity,
#      the panel's open extent (h + translationY), the fling threshold GateShade.FLING_DP_PER_S times the display's
#      density and the minimum travel dp(GateShade.FLING_MIN_TRAVEL_DP); it never names getScaledMinimumFlingVelocity
#      (NWP-20270101-06: that ~131 px/s threshold opened the shade on a short brush on lynx 2026121502; C-SHADE-FLING*
#      hold the rule: a downward fling at SystemUI's 250 dp/s opens only past 48 dp of travel, else the half-way rule);
#      CANCEL settles closed, and the tracker is obtained once and recycled on every end;
#   SHADE-ANIM openGateShade and closeGateShade settle through settleGateShade, which animates the panel's translationY
#      and the scrim's alpha over GateShade.SETTLE_MS and sets GONE only at the end of a current close;
#   SHADE-BACK onBackPressed closes an open shade and does nothing else;
#   SHADE-NO-SYSTEM ChooserActivity and GateShade name no expandNotificationsPanel, expandSettingsPanel or
#      EXPAND_STATUS_BAR; GateShade, the shade builder and GateFrame name no StatusBarManager or DISABLE_NONE; both
#      status-bar masks still hold DISABLE_EXPAND (2 lines);
#   SHADE-BRIGHTNESS (NWP-20270101-05; C-SHADE-GAMMA* hold GateShade.toBar and toLinear, SystemUI's gamma curve) the
#      manifest holds CONTROL_DISPLAY_BRIGHTNESS once; readShadeBrightness reads getBrightnessInfo() and sets the bar
#      through toBar, and names SCREEN_BRIGHTNESS_MODE (Auto) and no other SCREEN_BRIGHTNESS; a user's move only, past
#      the fromUser/shadeReading guard, writes setTemporaryBrightness, and onStopTrackingTouch writes setBrightness, each
#      through toLinear in its own try; no putInt of SCREEN_BRIGHTNESS is left in ChooserActivity; Auto (a GateSwitch)
#      writes SCREEN_BRIGHTNESS_MODE 1/0; prepareGateShade starts listenShadeBrightness (route a, then b, then the
#      timer c, by reflected field names), whose listener re-reads only this display, a VISIBLE shade and no finger on
#      the bar; stopShadeBrightness unregisters it and stops the timer, at the current close's GONE and in onDestroy; no
#      log there adds a value;
#   SHADE-PULL (NWP-20261206-30, NWP-20261215-04) the receiver acts only in user 0 through onGateShadePull; the
#      streamed status-bar pull follows the finger by the band drag's rules, and its PULL_END settles by releaseOpens
#      with the same extent, GateShade.FLING_DP_PER_S times the density and dp(GateShade.FLING_MIN_TRAVEL_DP), never
#      getScaledMinimumFlingVelocity (NWP-20270101-06);
#   NWP-20261225-14 (docs/product-decisions.md 2026-12-03, the shade's Wi-Fi and Airplane mode tiles; GateShade's
#   wifiSub, wifiSettled and airplaneSub are compiled with GateWifiName.java and GateAirplane.java,
#   C-SHADE-TILE-WORDS, C-SHADE-WIFISUB, C-SHADE-WIFISETTLED, C-SHADE-AIRSUB):
#   SHADE-TILES buildGateShade adds the tile row once, after the date and before the Brightness label, Wi-Fi then
#      Airplane mode at equal weight; each setter is called only inside its named Thread (nowhere-gate-wifi,
#      nowhere-gate-airplane), once in the file besides its declaration; a tile, its subtitle, its fill and the
#      offline-session line are set from the read value only, never the tapped one; the arrow closes the shade before
#      setContentView(buildWifiScreen()); the offline-session line starts GONE and its one other visibility follows the
#      read; setWifiEnabled( is inside setGateWifi's try, and the Wi-Fi screen's two (scanWifi, connectWifi) are the
#      only others; prepareGateShade (every open: the tap's and the swipe's) calls readShadeTiles, whose name read
#      lands only while the shade is VISIBLE; no log
#      there names a network;
#   SHADE-WIFI-FOLLOW (RF-001; C-SHADE-WIFISTATE pins GateShade.wifiFromState and the airplane sequence): airplane mode
#      moves the Wi-Fi radio by itself, so prepareGateShade registers one WIFI_STATE_CHANGED receiver (listenShadeWifi,
#      cleared in onDestroy) whose non-sticky broadcasts set the Wi-Fi tile (onShadeWifiState) while the shade is
#      VISIBLE and the tile's own write does not run; a moving radio reads null and takes no tap. While that write
#      runs, the write keeps the newest broadcast (GateShade.WifiWrite) and its end shows it, not the older read back,
#      so the next tap still wants the opposite of the radio (C-SHADE-WIFIWRITE runs the overlapping callbacks);
#   F1 GateFonts falls back to Typeface.create(Typeface.SANS_SERIF, w, false) and logs "gate font " + name;
#   P1 no colour literal in ChooserActivity (comments included), GateClock, GateFonts or GateTroubleSheet.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-gate-b3-java.sh            # the cases and the pins
#   bash test-gate-b3-java.sh --mutate   # ... plus broken copies that must each FAIL on their own assertion
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
CA="$SRC/ChooserActivity.java"
CASES_DIR="$root/core/chooser/tests/gate-b3"
FONT_DIR="$root/core/chooser/res/font"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
for f in "$CASES_DIR/GateB3Cases.java" "$CA" "$SRC/PopupSheet.java" "$SRC/GatePalette.java" \
    "$FONT_DIR/space_grotesk_light.ttf" "$FONT_DIR/space_grotesk_regular.ttf" "$FONT_DIR/inter_regular.ttf"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

# cases <src dir> -> 0 pass, 1 a case failed or a B3 class is missing (named), 3 it did not compile.
cases() {
  local src="$1" d out rc f
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  for f in GateClock GateFonts GateTroubleSheet GateShade GateFit; do
    [ -f "$src/$f.java" ] || { echo "--- FAIL C-MISSING: $f.java does not exist"; rm -rf "$d"; return 1; }
  done
  for f in GateClock GateFonts GateTroubleSheet GateShade GateFit GatePalette PopupSheet GateWifiName GateAirplane; do cp "$src/$f.java" "$d/src/com/nowhere/chooser/"; done
  cp "$CASES_DIR/GateB3Cases.java" "$d/src/com/nowhere/chooser/"
  if ! "$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$W" -d "$d/out" \
      $(find "$CASES_DIR/stubs" -name '*.java') "$d"/src/com/nowhere/chooser/*.java >&2; then
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dgate.font.dir="$FONT_DIR" -cp "$d/out" com.nowhere.chooser.GateB3Cases 2>&1); rc=$?
  printf '%s\n' "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ]
}

# code <file> -> the file without comment lines and trailing " // " comments.
code() { sed -E -e '/^[[:space:]]*(\/\/|\*|\/\*)/d' -e 's/[[:space:]]+\/\/[[:space:]].*$//' "$1"; }
# meth <code file> <name> -> the method's lines, from its 4-space declaration to its 4-space closing brace.
meth() {
  awk -v n="$2" '$0 ~ ("^    [a-zA-Z].* " n "\\(") && !f { f = 1 } f { print } f && /^    }$/ { exit }' "$1"
}
# count <text> <fixed string> -> the number of lines that hold it.
count() { local n; n=$(printf '%s\n' "$1" | grep -cF -- "$2"); echo "${n:-0}"; }
# lineof <text> <fixed string> -> the line number of the first line that holds it, or 0.
lineof() { local n; n=$(printf '%s\n' "$1" | grep -nF -- "$2" | head -1); n=${n%%:*}; echo "${n:-0}"; }
# need <pin> <text> <fixed string> <want count> -> rc 1 (with the reason) unless the text holds it exactly that often.
need() {
  local n; n=$(count "$2" "$3")
  [ "$n" = "$4" ] && return 0
  echo "--- FAIL $1: $n line(s) hold '$3', want $4"; return 1
}
# before <pin> <text> <a> <b> -> rc 1 unless the first line holding a comes before the first holding b (both present).
before() {
  local la lb; la=$(lineof "$2" "$3"); lb=$(lineof "$2" "$4")
  [ "$la" -gt 0 ] && [ "$lb" -gt 0 ] && [ "$la" -lt "$lb" ] && return 0
  echo "--- FAIL $1: '$3' (line $la) is not before '$4' (line $lb)"; return 1
}

FORBIDDEN='0[xX][0-9A-Fa-f]{8}|parseColor\(|Color\.(BLACK|WHITE|GRAY|DKGRAY|LTGRAY|RED|GREEN|BLUE|YELLOW|CYAN|MAGENTA)\b'

# pins <src dir> -> 0 when every pin holds, 1 (with each reason) when not.
pins() {
  local src="$1" ca caf all oc b x f n bad=0 g1 g2 bs gs rows want t th rest
  ca="$src/ChooserActivity.java"
  caf=$(mktemp -p "$W") || return 1
  code "$ca" > "$caf"
  all=$(cat "$caf")
  oc=$(meth "$caf" onCreate)
  [ -n "$oc" ] || { echo "--- FAIL K1: no onCreate in ChooserActivity"; return 1; }

  # K1 the three clocks (option B, NWP-20261202-46: the date is one TextClock again)
  b=$(meth "$caf" buildGateClock)
  bg=$b
  if [ -z "$b" ]; then echo "--- FAIL K1: no buildGateClock in ChooserActivity"; bad=1
  else
    for x in 'GateClock.hours(this);' 'GateClock.minutes(this);' 'GateClock.date(this);'; do
      need K1 "$b" "$x" 1 || bad=1
    done
    need K1 "$b" 'TextClock' 3 || bad=1
    n=$(printf '%s\n' "$b" | grep -cE '^ +android\.widget\.TextClock [a-zA-Z]+ = GateClock\.[a-zA-Z]+\(this\);$'); n=${n:-0}
    [ "$n" = 3 ] || { echo "--- FAIL K1: $n TextClock(s) in buildGateClock come from GateClock, want 3"; bad=1; }
  fi
  need K1 "$oc" 'buildGateClock(pal);' 1 || bad=1
  need K1 "$all" 'new android.widget.TextClock(' 0 || bad=1
  need K1 "$all" 'new TextClock(' 0 || bad=1

  # K2 the clock reads nothing a person typed or a daemon said
  for f in "$b" "$( [ -f "$src/GateClock.java" ] && code "$src/GateClock.java")"; do
    for x in Field resumeName subTitle sendDaemon daemonCmd DaemonSocket profile; do
      n=$(count "$f" "$x")
      [ "$n" = 0 ] || { echo "--- FAIL K2: the clock code names $x on $n line(s)"; bad=1; }
    done
  done
  [ -f "$src/GateClock.java" ] || { echo "--- FAIL K2: GateClock.java does not exist"; bad=1; }

  # C1 option B: the hours, the minutes, the date, each the block's own child, in that order; no row or column
  need C1 "$bg" 'block.addView(hours, new LinearLayout.LayoutParams(WRAP, WRAP));' 1 || bad=1
  need C1 "$bg" 'LinearLayout.LayoutParams minutesLp = new LinearLayout.LayoutParams(WRAP, WRAP);' 1 || bad=1
  need C1 "$bg" 'minutesLp.topMargin = -spPx(sizes.minutesPullSp);' 1 || bad=1
  need C1 "$bg" 'minutesLp.' 1 || bad=1
  need C1 "$bg" 'block.addView(minutes, minutesLp);' 1 || bad=1
  need C1 "$bg" 'block.setPadding(dp(28), spPx(sizes.clockTopSp), dp(28), 0);' 1 || bad=1
  need C1 "$bg" 'block.setPadding(' 1 || bad=1
  need C1 "$bg" 'dateLp.topMargin = spPx(sizes.dateTopSp);' 1 || bad=1
  need C1 "$bg" 'dateLp.' 1 || bad=1
  need C1 "$bg" 'block.addView(date, dateLp);' 1 || bad=1
  before C1 "$bg" 'block.addView(hours, ' 'block.addView(minutes, ' || bad=1
  before C1 "$bg" 'block.addView(minutes, ' 'block.addView(date, ' || bad=1
  need C1 "$bg" 'new LinearLayout(this)' 1 || bad=1
  need C1 "$bg" 'block.addView(' 3 || bad=1
  # C1 the one sizing call (NWP-20270106-07): the width, the height, the measured dp per sp, never the font scale
  need C1 "$bg" 'android.content.res.Configuration cfg = getResources().getConfiguration();' 1 || bad=1
  need C1 "$bg" 'android.util.DisplayMetrics dm = getResources().getDisplayMetrics();' 1 || bad=1
  need C1 "$(printf '%s' "$bg" | tr -s ' \n' ' ')" 'float dpPerSp = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, GateClock.DIGIT_SP, dm) / (GateClock.DIGIT_SP * dm.density);' 1 || bad=1
  need C1 "$bg" 'GateClock.Sizes sizes = GateClock.sizes(cfg.screenWidthDp, cfg.screenHeightDp, dpPerSp);' 1 || bad=1
  need C1 "$all" 'GateClock.sizes(' 1 || bad=1
  need C1 "$bg" '.fontScale' 0 || bad=1
  need C1 "$bg" 'clockDigits(hours, pal.title, sizes);' 1 || bad=1
  need C1 "$bg" 'clockDigits(minutes, pal.accent, sizes);' 1 || bad=1
  need C1 "$bg" 'clockDateLine(date, pal.secondary, sizes);' 1 || bad=1

  # C2 the tagline on its own line under the date
  x=$(printf '%s\n' "$bg" | grep -F 'block.addView(' | tail -1 | sed -E 's/^[[:space:]]+//')
  [ "$x" = 'block.addView(date, dateLp);' ] || {
    echo "--- FAIL C2: the clock block's last child is '$x', want 'block.addView(date, dateLp);'"; bad=1; }
  need C2 "$oc" 'LinearLayout clockBlock = buildGateClock(pal);' 1 || bad=1
  need C2 "$oc" 'clockBlock.addView(' 1 || bad=1
  need C2 "$oc" 'clockBlock.addView(sub, subLp);' 1 || bad=1
  need C2 "$oc" 'subTitle = sub;' 1 || bad=1
  before C2 "$oc" 'LinearLayout clockBlock = buildGateClock(pal);' 'clockBlock.addView(sub, subLp);' || bad=1
  before C2 "$oc" 'clockBlock.addView(sub, subLp);' 'gateRoot.addView(clockBlock, ' || bad=1

  # C3 the digits' size and line height and the date's size come from GateClock.sizes, in sp
  b=$(meth "$caf" clockDigits)
  need C3 "$b" 't.setTextSize(TypedValue.COMPLEX_UNIT_SP, sizes.digitSp);' 1 || bad=1
  need C3 "$b" 't.setTextSize(' 1 || bad=1
  need C3 "$b" 't.setLineHeight(spPx(sizes.lineHeightSp));' 1 || bad=1
  b=$(meth "$caf" clockDateLine)
  need C3 "$b" 't.setTextSize(TypedValue.COMPLEX_UNIT_SP, sizes.dateSp);' 1 || bad=1
  need C3 "$b" 't.setTextSize(' 1 || bad=1
  # the reference size is read twice, both in C1's measure (its ratio); the other reference sizes never
  n=$(printf '%s\n' "$all" | grep -oF 'GateClock.DIGIT_SP' | wc -l); n=$((n))
  [ "$n" = 2 ] || { echo "--- FAIL C3: ChooserActivity reads GateClock.DIGIT_SP $n time(s), want 2 (the one measure)"; bad=1; }
  for x in LINE_HEIGHT_SP MINUTES_PULL_SP CLOCK_TOP_SP DATE_TOP_SP; do
    need C3 "$all" "GateClock.$x" 0 || bad=1
  done
  need C3 "$all" 'GAP_SP' 0 || bad=1
  if [ -f "$src/GateClock.java" ]; then need C3 "$(code "$src/GateClock.java")" 'GAP_SP' 0 || bad=1; fi
  need C3 "$(meth "$caf" spPx)" 'return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, getResources().getDisplayMetrics()));' 1 || bad=1

  # T1 lockGateForm's list
  b=$(meth "$caf" lockGateForm)
  x=$(printf '%s\n' "$b" | awk '/View\[\] vs = \{/ { f = 1 } f { print } f && /\};/ { exit }')
  n=$(printf '%s\n' "$x" | grep -ow 'troubleLink' | wc -l)
  [ "$n" = 1 ] || { echo "--- FAIL T1: lockGateForm's View[] list holds troubleLink $n time(s), want 1"; bad=1; }

  # T2 resume hides it, leaving resume shows it
  b=$(meth "$caf" enterResumeMode)
  need T2 "$b" 'troubleLink.setVisibility(View.GONE);' 1 || bad=1
  need T2 "$b" 'troubleLink.setVisibility(View.VISIBLE' 0 || bad=1
  b=$(meth "$caf" exitResumeMode)
  need T2 "$b" 'troubleLink.setVisibility(View.VISIBLE);' 1 || bad=1

  # T3 the two old links are in no layout
  need T3 "$all" 'forgotLink' 0 || bad=1
  need T3 "$all" 'restoreDeviceLink' 0 || bad=1

  # T4 the link, the sheet and its two destinations
  need T4 "$oc" 'troubleLink.setOnClickListener(v -> openTroubleSheet());' 1 || bad=1
  need T4 "$oc" 'troubleLink.setText(GateTroubleSheet.TITLE);' 1 || bad=1
  b=$(meth "$caf" openTroubleSheet)
  need T4 "$b" 'troubleSheet = SheetDialog.picker(this, GateTroubleSheet.model(multiDeviceEnabled()), i -> {' 1 || bad=1
  before T4 "$b" 'if (i == GateTroubleSheet.FORGOT_INDEX) {' 'gateSubScreen = buildRecoverScreen();' || bad=1
  before T4 "$b" '} else if (i == GateTroubleSheet.RESTORE_INDEX) {' 'pickRestoreDevice();' || bad=1
  before T4 "$b" 'gateSubScreen = buildRecoverScreen();' '} else if (i == GateTroubleSheet.RESTORE_INDEX) {' || bad=1

  # O1 the shield, in the gate shade's row, right of the sun/moon (NWP-20261224-07: it was the top bar)
  need O1 "$oc" 'ownerGlyph = new OwnerGlyphView(this, pal.glyph, getResources().getDisplayMetrics().density);' 1 || bad=1
  need O1 "$oc" 'ownerGlyph.setContentDescription("Owner settings");' 1 || bad=1
  need O1 "$oc" 'ownerGlyph.setOnClickListener(v -> { closeGateShade(); openOwnerMode(); });' 1 || bad=1
  need O1 "$all" 'shadeCell(ownerGlyph' 1 || bad=1
  need O1 "$all" 'addView(ownerGlyph' 0 || bad=1
  before O1 "$oc" 'shadeRow.addView(lookCell, ' 'shadeRow.addView(shadeCell(ownerGlyph, ' || bad=1

  # E1 Emergency call, once, dangerText, on the bottom line
  need E1 "$oc" 'emergencyLink()' 1 || bad=1
  need E1 "$oc" 'TextView emerg = emergencyLink();' 1 || bad=1
  need E1 "$oc" 'emerg.setTextColor(pal.dangerText);' 1 || bad=1
  need E1 "$oc" 'bottomRow.addView(emerg, ' 1 || bad=1
  before E1 "$oc" 'TextView emerg = emergencyLink();' 'bottomRow.addView(emerg, ' || bad=1

  # E2 Emergency call: whole, one line, at least 48dp both ways, the bottom line's last child
  b=$(meth "$caf" emergencyLink)
  need E2 "$b" 'emerg.setSingleLine(true);' 1 || bad=1
  for x in MinHeight MinWidth; do
    n=$(printf '%s\n' "$b" | sed -nE "s/^ +emerg\.set$x\(dp\(([0-9]+)\)\);$/\1/p" | head -1)
    [ -n "$n" ] && [ "$n" -ge 48 ] || { echo "--- FAIL E2: emergencyLink's set$x is '${n:-none}' dp, want at least 48"; bad=1; }
    need E2 "$b" "emerg.set$x(" 1 || bad=1
  done
  n=$(printf '%s\n' "$b" | grep -cE 'setEllipsize|setMaxLines|setLines\(|setHeight\(|setWidth\(|setMaxWidth|setMaxHeight|setAutoSizeText'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL E2: emergencyLink caps, cuts or resizes Emergency call on $n line(s)"; bad=1; }
  n=$(printf '%s\n' "$all" | grep -cE '(^|[^a-zA-Z])emerg[a-zA-Z]*\.setEllipsize'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL E2: $n line(s) ellipsize Emergency call"; bad=1; }
  need E2 "$oc" 'bottomRow.addView(emerg, new LinearLayout.LayoutParams(WRAP, WRAP));' 1 || bad=1
  x=$(printf '%s\n' "$oc" | grep -F 'bottomRow.addView(' | tail -1 | sed -E 's/^[[:space:]]+//')
  [ "$x" = 'bottomRow.addView(emerg, new LinearLayout.LayoutParams(WRAP, WRAP));' ] || {
    echo "--- FAIL E2: the bottom line's last child is '$x', want Emergency call"; bad=1; }
  n=$(printf '%s\n' "$oc" | grep -E '^ +emerg\.' | grep -cvxF \
    -e '        emerg.setTextColor(pal.dangerText);' -e '        emerg.setTypeface(GateFonts.body(this, 500));' \
    -e '        emerg.setPadding(dp(8), 0, 0, 0);'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL E2: onCreate changes Emergency call beyond its colour, face and padding on $n line(s)"; bad=1; }

  # E3 the footnote: full text, weight 1, free to wrap
  need E3 "$oc" 'footer.setText("no account · nothing kept on this device");' 1 || bad=1
  need E3 "$oc" 'bottomRow.addView(footer, new LinearLayout.LayoutParams(0, WRAP, 1f));' 1 || bad=1
  before E3 "$oc" 'bottomRow.addView(footer, ' 'bottomRow.addView(emerg, ' || bad=1
  n=$(printf '%s\n' "$all" | grep -cE '(^|[^a-zA-Z])footer(View)?\.(setSingleLine|setMaxLines|setLines|setEllipsize|setHorizontallyScrolling|setMaxWidth)'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL E3: $n line(s) make the footnote single-line, capped or ellipsized"; bad=1; }

  # B3-EMERGENCY-RESUME footerView is the footnote only; Emergency call is its sibling and resume never hides it
  need B3-EMERGENCY-RESUME "$oc" 'TextView footer = new TextView(this);' 1 || bad=1
  need B3-EMERGENCY-RESUME "$all" 'footerView = ' 1 || bad=1
  need B3-EMERGENCY-RESUME "$oc" 'footerView = footer;' 1 || bad=1
  need B3-EMERGENCY-RESUME "$oc" 'bottomRow.addView(footer, ' 1 || bad=1
  need B3-EMERGENCY-RESUME "$oc" 'gateColumn.addView(bottomRow, ' 1 || bad=1
  b=$(meth "$caf" enterResumeMode)
  for x in 'bottomRow' 'emerg' 'gateRoot'; do
    n=$(printf '%s\n' "$b" | grep -cE "\\b$x\\b"); n=${n:-0}
    [ "$n" = 0 ] || { echo "--- FAIL B3-EMERGENCY-RESUME: enterResumeMode names $x"; bad=1; }
  done

  # FIT (NWP-20270101-18) the two two-item rows stack when side by side they do not fit; the bottom line is under the scroll
  need FIT "$oc" 'LinearLayout linkRow = new FitRow(this);' 1 || bad=1
  need FIT "$oc" 'LinearLayout bottomRow = new FitRow(this);' 1 || bad=1
  need FIT "$all" 'new FitRow(' 2 || bad=1
  b=$(awk '/^    private static final class FitRow extends LinearLayout \{$/ { f = 1 } f { print } f && /^    }$/ { exit }' "$caf")
  [ -n "$b" ] || { echo "--- FAIL FIT: no FitRow class in ChooserActivity"; bad=1; }
  x=$(printf '%s\n' "$b" | awk '/ onMeasure\(int widthSpec, int heightSpec\) \{$/ { f = 1 } f { print } f && /^        }$/ { exit }')
  need FIT "$x" 'protected void onMeasure(int widthSpec, int heightSpec) {' 1 || bad=1
  need FIT "$x" 'GateFit.stacks(' 1 || bad=1
  need FIT "$x" 'boolean stack = GateFit.stacks(startW, endW, MeasureSpec.getSize(widthSpec) - getPaddingLeft() - getPaddingRight());' 1 || bad=1
  need FIT "$x" 'int want = stack ? LinearLayout.VERTICAL : LinearLayout.HORIZONTAL;' 1 || bad=1
  need FIT "$x" 'VERTICAL' 1 || bad=1
  need FIT "$x" 'HORIZONTAL' 1 || bad=1
  need FIT "$x" 'setOrientation(want);' 1 || bad=1
  need FIT "$x" 'start.measure(free, free);' 1 || bad=1
  need FIT "$x" 'end.measure(free, free);' 1 || bad=1
  need FIT "$x" 's.weight = stack ? 0f : 1f;' 1 || bad=1
  need FIT "$x" 'e.gravity = stack ? Gravity.END : -1;' 1 || bad=1
  need FIT "$x" 'setLayoutParams(' 0 || bad=1
  need FIT "$x" 'requestLayout(' 0 || bad=1
  before FIT "$x" 'setOrientation(want);' 'super.onMeasure(widthSpec, heightSpec);' || bad=1
  need FIT "$oc" 'LinearLayout gateColumn = new LinearLayout(this);' 1 || bad=1
  need FIT "$oc" 'gateColumn.setOrientation(LinearLayout.VERTICAL);' 1 || bad=1
  need FIT "$oc" 'gateColumn.addView(' 2 || bad=1
  need FIT "$oc" 'gateColumn.addView(gateScroll, new LinearLayout.LayoutParams(MATCH, 0, 1f));' 1 || bad=1
  need FIT "$oc" 'gateColumn.addView(bottomRow, new LinearLayout.LayoutParams(MATCH, WRAP));' 1 || bad=1
  before FIT "$oc" 'gateColumn.addView(gateScroll, ' 'gateColumn.addView(bottomRow, ' || bad=1
  need FIT "$all" 'addView(bottomRow' 1 || bad=1
  need FIT "$all" 'gateRoot.addView(bottomRow' 0 || bad=1
  need FIT "$oc" 'gateFrame.addView(gateColumn);' 1 || bad=1
  need FIT "$all" 'addView(gateScroll' 1 || bad=1
  before FIT "$oc" 'gateFrame.addView(gateColumn);' 'gateFrame.addView(buildGateHandle(pal), ' || bad=1
  before FIT "$oc" 'gateFrame.addView(gateColumn);' 'gateFrame.addView(gateShade, ' || bad=1
  before FIT "$oc" 'bottomRow.addView(emerg, ' 'gateColumn.addView(bottomRow, ' || bad=1

  # B3-SCREENOFF-TROUBLE / -RESTORE
  b=$(meth "$caf" closeScreenOffSurfaces)
  need B3-SCREENOFF-TROUBLE "$b" 'if (troubleSheet != null) { troubleSheet.dismiss(); troubleSheet = null; }' 1 || bad=1
  need B3-SCREENOFF-RESTORE "$b" 'if (restorePicker != null) { restorePicker.dismiss(); restorePicker = null; }' 1 || bad=1
  need B3-SCREENOFF-RESTORE "$(meth "$caf" pickRestoreDevice)" 'restorePicker = SheetDialog.picker(this, GateSheets.restore(labels), which -> {' 1 || bad=1
  need B3-SCREENOFF-RESTORE "$all" '    private android.app.Dialog troubleSheet, restorePicker;' 1 || bad=1

  # B3-RESTORE-GENERATION
  g1=$(printf '%s\n' "$b" | sed -n '2p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'gateSurfaceGen++;' ] || { echo "--- FAIL B3-RESTORE-GENERATION: closeScreenOffSurfaces' first statement is '$g1', want 'gateSurfaceGen++;'"; bad=1; }
  need B3-RESTORE-GENERATION "$all" 'gateSurfaceGen++' 1 || bad=1
  n=$(printf '%s\n' "$all" | grep -E 'gateSurfaceGen[[:space:]]*(=[^=]|\+=|-=|--)' | grep -cvF 'final int surfaceGen = gateSurfaceGen;'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL B3-RESTORE-GENERATION: $n other line(s) write gateSurfaceGen"; bad=1; }
  b=$(meth "$caf" pickRestoreDevice)
  need B3-RESTORE-GENERATION "$b" 'final int surfaceGen = gateSurfaceGen;' 1 || bad=1
  before B3-RESTORE-GENERATION "$b" 'final int surfaceGen = gateSurfaceGen;' 'new Thread(() -> {' || bad=1
  g1=$(printf '%s\n' "$b" | grep -A1 -F 'runOnUiThread(() -> {' | sed -n '2p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'if (surfaceGen != gateSurfaceGen) return;' ] || {
    echo "--- FAIL B3-RESTORE-GENERATION: the UI callback's first line is '$g1', want the generation guard"; bad=1; }
  g2=$(lineof "$b" 'if (surfaceGen != gateSurfaceGen) return;')
  before B3-RESTORE-GENERATION "$b" 'if (surfaceGen != gateSurfaceGen) return;' 'SheetDialog.picker(' || bad=1
  [ "$g2" -gt 0 ] && [ "$(printf '%s\n' "$b" | sed -n "1,${g2}p" | grep -cF 'showMsg("No other devices')" = 0 ] || {
    echo "--- FAIL B3-RESTORE-GENERATION: the empty-list message comes before the guard"; bad=1; }

  # B3-TOUCH every top-bar control is a 44dp view (a margin takes no tap), and LookGlyphView draws inside its padding,
  # so the sun/moon fills its 44dp target and still draws the 19dp glyph (RF-001)
  b=$(meth "$caf" shadeCell)
  need B3-TOUCH "$b" 'disc.addView(control, new android.widget.FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER));' 1 || bad=1
  need B3-TOUCH "$b" 'addView(control' 1 || bad=1
  # SHADE-ROUND each of the four is a round button (RF-001): the control sits centred in a 56dp disc, an OVAL drawn in
  # palette roles (chipBg, a chipLn ring), and the disc, not the bare control, is what the cell holds
  need SHADE-ROUND "$b" 'round.setShape(GradientDrawable.OVAL);' 1 || bad=1
  need SHADE-ROUND "$b" 'round.setColor(pal.chipBg);' 1 || bad=1
  need SHADE-ROUND "$b" 'round.setStroke(Math.max(1, dp(1)), pal.chipLn);' 1 || bad=1
  need SHADE-ROUND "$b" 'disc.setBackground(round);' 1 || bad=1
  need SHADE-ROUND "$b" 'cell.addView(disc, new LinearLayout.LayoutParams(dp(56), dp(56)));' 1 || bad=1
  need SHADE-ROUND "$b" 'cell.addView(control' 0 || bad=1
  before SHADE-ROUND "$b" 'disc.addView(control, ' 'cell.addView(disc, ' || bad=1
  for x in ownerGlyph lookGlyph helpIcon gear; do
    need B3-TOUCH "$all" "shadeCell($x, " 1 || bad=1
  done
  need B3-TOUCH "$oc" 'lookGlyph.setPadding(dp(8), dp(8), dp(8), dp(8));' 1 || bad=1
  n=$(printf '%s\n' "$oc" | grep -cE 'look[A-Za-z]*\.(leftMargin|rightMargin|topMargin|bottomMargin)'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL B3-TOUCH: onCreate gives the sun/moon a margin on $n line(s)"; bad=1; }
  b=$(awk '/^    private static final class LookGlyphView / { f = 1 } f { print } f && /^    }$/ { exit }' "$caf")
  need B3-TOUCH "$b" 'int w = getWidth() - getPaddingLeft() - getPaddingRight(), h = getHeight() - getPaddingTop() - getPaddingBottom();' 1 || bad=1
  need B3-TOUCH "$b" 'float s = Math.min(w, h) * (22f / 32f) / 24f;' 1 || bad=1
  need B3-TOUCH "$b" 'float ox = getPaddingLeft() + (w - 24f * s) / 2f, oy = getPaddingTop() + (h - 24f * s) / 2f;' 1 || bad=1

  # SHADE-TOPBAR the spore and the wordmark only, at the height the 44dp row gave it
  need SHADE-TOPBAR "$oc" 'topBar.setMinimumHeight(dp(58));' 1 || bad=1
  need SHADE-TOPBAR "$oc" 'topBar.setGravity(Gravity.CENTER_VERTICAL);' 1 || bad=1
  need SHADE-TOPBAR "$oc" 'topBar.setPadding(dp(28), dp(14), dp(12), 0);' 1 || bad=1
  need SHADE-TOPBAR "$all" 'topBar.addView(' 2 || bad=1
  need SHADE-TOPBAR "$oc" 'topBar.addView(spore, new LinearLayout.LayoutParams(dp(30), dp(16)));' 1 || bad=1
  need SHADE-TOPBAR "$oc" 'topBar.addView(title, titleLp);' 1 || bad=1

  # SHADE-ORDER the four cells, once each, in the decided order; the row in the shade; the time and the date
  rows=$(printf '%s\n' "$all" | grep -F 'shadeRow.addView(' | sed -E 's/^[[:space:]]+//; s/, new LinearLayout\.LayoutParams.*$//')
  want=$(printf '%s\n' 'shadeRow.addView(lookCell' 'shadeRow.addView(shadeCell(ownerGlyph, "Owner settings", pal)' \
    'shadeRow.addView(shadeCell(helpIcon, "Help", pal)' 'shadeRow.addView(shadeCell(gear, "Settings", pal)')
  [ "$rows" = "$want" ] || { echo "--- FAIL SHADE-ORDER: the shade's row adds"; printf '%s\n' "$rows" | sed 's/^/      /'; echo "      want look, owner, help, gear"; bad=1; }
  need SHADE-ORDER "$oc" 'LinearLayout lookCell = shadeCell(lookGlyph, GateLookGlyph.description(GatePalette.active()), pal);' 1 || bad=1
  need SHADE-ORDER "$oc" 'gateShade = buildGateShade(pal, shadeRow);' 1 || bad=1
  bs=$(meth "$caf" buildGateShade)
  [ -n "$bs" ] || { echo "--- FAIL SHADE-ORDER: no buildGateShade in ChooserActivity"; bad=1; }
  need SHADE-ORDER "$bs" 'panel.addView(shadeRow, rowLp);' 1 || bad=1
  need SHADE-ORDER "$bs" 'android.widget.TextClock time = GateShade.time(this);' 1 || bad=1
  need SHADE-ORDER "$bs" 'android.widget.TextClock date = GateClock.date(this);' 1 || bad=1
  before SHADE-ORDER "$bs" 'panel.addView(time, ' 'panel.addView(date, ' || bad=1
  before SHADE-ORDER "$bs" 'panel.addView(date, ' 'panel.addView(bLabel, ' || bad=1
  before SHADE-ORDER "$bs" 'panel.addView(bRow, ' 'panel.addView(shadeRow, ' || bad=1

  # SHADE-ROUTE today's handlers, the shade closed first; Help's listener byte for byte (gate-help-combo T17)
  need SHADE-ROUTE "$oc" 'lookGlyph.setOnClickListener(v -> { closeGateShade(); toggleGateLook(); });' 1 || bad=1
  need SHADE-ROUTE "$oc" 'helpIcon.setOnClickListener(v -> showGateHelp());' 1 || bad=1
  need SHADE-ROUTE "$oc" 'gear.setOnClickListener(v -> { closeGateShade(); setContentView(buildSettingsScreen()); });' 1 || bad=1
  g1=$(meth "$caf" showGateHelp | sed -n '2p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'closeGateShade();' ] || { echo "--- FAIL SHADE-ROUTE: showGateHelp's first statement is '$g1', want 'closeGateShade();'"; bad=1; }

  # SHADE-OPEN one guarded start, reached by the handle and the swipe
  b=$(meth "$caf" prepareGateShade)
  g1=$(printf '%s\n' "$b" | sed -n '2p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'if (!GateShade.mayOpen(gateFormLocked)) return false;' ] || {
    echo "--- FAIL SHADE-OPEN: prepareGateShade's first statement is '$g1', want the mayOpen guard"; bad=1; }
  need SHADE-OPEN "$b" 'readShadeBrightness();' 1 || bad=1
  need SHADE-OPEN "$all" 'GateShade.mayOpen(' 1 || bad=1
  need SHADE-OPEN "$all" 'gateShade.setVisibility(View.VISIBLE)' 1 || bad=1
  need SHADE-OPEN "$b" 'gateShade.setVisibility(View.VISIBLE);' 1 || bad=1
  need SHADE-OPEN "$all" 'openGateShade()' 3 || bad=1   # the declaration, the handle, onGateShadePull (NWP-20261206-30)
  need SHADE-OPEN "$all" 'prepareGateShade()' 4 || bad=1   # the declaration, openGateShade, the band swipe, the status-bar pull's start (NWP-20261215-04)
  x=$(meth "$caf" buildGateHandle)
  need SHADE-OPEN "$x" 'hit.setOnClickListener(v -> openGateShade());' 1 || bad=1
  need SHADE-OPEN "$x" 'hit.setContentDescription(GateShade.HANDLE_DESC);' 1 || bad=1
  need SHADE-OPEN "$x" 'g.setColor(pal.glyph);' 1 || bad=1
  gs=$(awk '/^    private final class GateFrame / { f = 1 } f { print } f && /^    }$/ { exit }' "$caf")
  need SHADE-OPEN "$oc" 'GateFrame gateFrame = new GateFrame(this, false);' 1 || bad=1
  need SHADE-OPEN "$(meth "$caf" lockGateForm)" 'gateFormLocked = lock;' 1 || bad=1
  need SHADE-OPEN "$all" 'gateFormLocked = ' 1 || bad=1

  # SHADE-CLOSE
  need SHADE-CLOSE "$(meth "$caf" lockGateForm)" 'if (lock) closeGateShade();' 1 || bad=1
  b=$(meth "$caf" closeScreenOffSurfaces)
  g1=$(printf '%s\n' "$b" | sed -n '3p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'closeGateShade();' ] || { echo "--- FAIL SHADE-CLOSE: closeScreenOffSurfaces' second statement is '$g1', want 'closeGateShade();'"; bad=1; }
  b=$(meth "$caf" closeGateShade)
  need SHADE-CLOSE "$b" 'settleGateShade(false);' 1 || bad=1
  n=$(printf '%s\n' "$b" | wc -l)
  [ "$n" = 3 ] || { echo "--- FAIL SHADE-CLOSE: closeGateShade is $n lines, want 3 (it hides the shade and runs no route)"; bad=1; }
  need SHADE-CLOSE "$bs" 'scrim.setOnClickListener(v -> closeGateShade());' 1 || bad=1
  need SHADE-CLOSE "$bs" 'GateFrame shade = new GateFrame(this, true);' 1 || bad=1
  need SHADE-CLOSE "$bs" 'shade.setVisibility(View.GONE);' 1 || bad=1

  # SHADE-DRAG the shade follows the finger (NWP-20261225-13): a drag, not a jump, on both sides
  need SHADE-DRAG "$gs" 'if (GateShade.opensOnSwipe(downY, dy, dx, dp(GateShade.EDGE_DP), slop) && prepareGateShade()) {' 1 || bad=1
  need SHADE-DRAG "$gs" 'swiped = true; dragGen = gateShadeGen; startTy = gateShadePanel.getTranslationY(); return true;' 1 || bad=1
  before SHADE-DRAG "$gs" 'if (GateShade.opensOnSwipe(downY, dy, dx, dp(GateShade.EDGE_DP), slop) && prepareGateShade()) {' 'swiped = true; dragGen = gateShadeGen; startTy = ' || bad=1
  need SHADE-DRAG "$gs" 'openGateShade()' 0 || bad=1
  # RF-001: a locked form never starts the shade's drag up (it would cancel lockGateForm's close)
  need SHADE-DRAG "$gs" 'if (GateShade.closesOnSwipe(dy, dx, slop, gateFormLocked) && gateShadePanel != null) {' 1 || bad=1
  need SHADE-DRAG "$gs" 'GateShade.closesOnSwipe(' 1 || bad=1
  # RF-002: both sides take the panel where it stands, so a drag that interrupts an animation never jumps
  need SHADE-DRAG "$gs" 'swiped = true; dragGen = holdGateShade(); startTy = gateShadePanel.getTranslationY(); return true;' 1 || bad=1
  need SHADE-DRAG "$gs" 'startTy = gateShadePanel.getTranslationY();' 2 || bad=1
  need SHADE-DRAG "$gs" 'startTy = ' 2 || bad=1
  need SHADE-DRAG "$gs" 'boolean live = dragGen == gateShadeGen && gateShadePanel != null && gateShadeScrim != null;' 1 || bad=1
  need SHADE-DRAG "$gs" 'if (!live || i < 0) return true;' 1 || bad=1
  need SHADE-DRAG "$gs" 'float ty = GateShade.dragTranslation(startTy, dy, h);' 1 || bad=1
  need SHADE-DRAG "$gs" 'gateShadePanel.setTranslationY(ty);' 1 || bad=1
  need SHADE-DRAG "$gs" 'gateShadeScrim.setAlpha(GateShade.SCRIM_ALPHA * GateShade.dragFraction(h + ty, h));' 1 || bad=1
  before SHADE-DRAG "$gs" 'if (!live || i < 0) return true;' 'gateShadePanel.setTranslationY(ty);' || bad=1
  b=$(meth "$caf" prepareGateShade)
  need SHADE-DRAG "$b" 'gateShadePanel.setTranslationY(-gateShadeHeight());' 1 || bad=1
  need SHADE-DRAG "$b" 'gateShadeScrim.setAlpha(0f);' 1 || bad=1
  before SHADE-DRAG "$b" 'gateShadePanel.setTranslationY(-gateShadeHeight());' 'gateShade.setVisibility(View.VISIBLE);' || bad=1
  need SHADE-DRAG "$bs" 'gateShadePanel = panel;' 1 || bad=1
  need SHADE-DRAG "$bs" 'gateShadeScrim = scrim;' 1 || bad=1
  need SHADE-DRAG "$all" 'gateShadePanel = ' 1 || bad=1
  need SHADE-DRAG "$all" 'gateShadeScrim = ' 1 || bad=1

  # SHADE-SETTLE a release settles by its fraction and velocity; a cancel closes; the tracker never leaks
  need SHADE-SETTLE "$gs" 'if (vt != null) { vt.computeCurrentVelocity(1000); vy = vt.getYVelocity(pointer); }' 1 || bad=1
  # NWP-20270101-06: the fling threshold is SystemUI's shade threshold at the display's density, and a fling opens only
  # past the minimum travel; the platform's minimum fling (about 131 px/s on lynx) opened the shade on a brush
  need SHADE-SETTLE "$gs" 'float fling = GateShade.FLING_DP_PER_S * getContext().getResources().getDisplayMetrics().density;' 1 || bad=1
  need SHADE-SETTLE "$gs" 'settleGateShade(GateShade.releaseOpens(gateFormLocked, GateShade.dragFraction(h + gateShadePanel.getTranslationY(), h), h + gateShadePanel.getTranslationY(), vy, fling, dp(GateShade.FLING_MIN_TRAVEL_DP)));' 1 || bad=1
  need SHADE-SETTLE "$gs" 'getScaledMinimumFlingVelocity' 0 || bad=1
  need SHADE-SETTLE "$gs" 'float fling = ' 1 || bad=1
  need SHADE-SETTLE "$gs" 'settleGateShade(' 2 || bad=1
  need SHADE-SETTLE "$gs" 'if (live) settleGateShade(false);' 1 || bad=1
  before SHADE-SETTLE "$gs" '} else if (a == android.view.MotionEvent.ACTION_UP) {' 'settleGateShade(GateShade.releaseOpens(' || bad=1
  before SHADE-SETTLE "$gs" 'settleGateShade(GateShade.releaseOpens(' '} else if (a == android.view.MotionEvent.ACTION_CANCEL) {' || bad=1
  before SHADE-SETTLE "$gs" '} else if (a == android.view.MotionEvent.ACTION_CANCEL) {' 'if (live) settleGateShade(false);' || bad=1
  need SHADE-SETTLE "$gs" 'vt = android.view.VelocityTracker.obtain();' 1 || bad=1
  need SHADE-SETTLE "$gs" 'if (vt != null) { vt.recycle(); vt = null; }' 1 || bad=1
  need SHADE-SETTLE "$gs" 'dropTracker();' 5 || bad=1
  need SHADE-SETTLE "$gs" 'if (a == android.view.MotionEvent.ACTION_UP || a == android.view.MotionEvent.ACTION_CANCEL) { dropTracker(); return false; }' 1 || bad=1

  # SHADE-ANIM the handle's tap, Back, a locked form and a route animate the shade over SETTLE_MS; GONE at the end
  b=$(meth "$caf" openGateShade | sed -E 's/^[[:space:]]+//')
  want=$(printf '%s\n' 'private void openGateShade() {' 'if (!prepareGateShade()) return;' 'settleGateShade(true);' '}')
  [ "$b" = "$want" ] || { echo "--- FAIL SHADE-ANIM: openGateShade is not exactly prepare, then settle open"; printf '%s\n' "$b" | sed 's/^/      /'; bad=1; }
  b=$(meth "$caf" closeGateShade | sed -E 's/^[[:space:]]+//')
  want=$(printf '%s\n' 'private void closeGateShade() {' 'settleGateShade(false);' '}')
  [ "$b" = "$want" ] || { echo "--- FAIL SHADE-ANIM: closeGateShade is not exactly a settle closed"; printf '%s\n' "$b" | sed 's/^/      /'; bad=1; }
  b=$(meth "$caf" settleGateShade)
  g1=$(printf '%s\n' "$b" | sed -n '2p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'final int gen = holdGateShade();' ] || { echo "--- FAIL SHADE-ANIM: settleGateShade's first statement is '$g1', want 'final int gen = holdGateShade();'"; bad=1; }
  need SHADE-ANIM "$b" 'gateShadePanel.animate().translationY(open ? 0f : -gateShadeHeight()).setDuration(GateShade.SETTLE_MS)' 1 || bad=1
  need SHADE-ANIM "$b" '.withEndAction(() -> { if (!open && gen == gateShadeGen) { gateShade.setVisibility(View.GONE); stopShadeBrightness(); } });' 1 || bad=1
  need SHADE-ANIM "$b" 'gateShadeScrim.animate().alpha(open ? GateShade.SCRIM_ALPHA : 0f).setDuration(GateShade.SETTLE_MS);' 1 || bad=1
  need SHADE-ANIM "$all" 'gateShade.setVisibility(View.GONE)' 1 || bad=1
  b=$(meth "$caf" holdGateShade)
  need SHADE-ANIM "$b" 'if (gateShadePanel != null) gateShadePanel.animate().cancel();' 1 || bad=1
  need SHADE-ANIM "$b" 'if (gateShadeScrim != null) gateShadeScrim.animate().cancel();' 1 || bad=1
  need SHADE-ANIM "$b" 'return ++gateShadeGen;' 1 || bad=1
  n=$(printf '%s\n' "$all" | grep -cE 'gateShadeGen[[:space:]]*(=[^=]|\+=|-=|--|\+\+)'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL SHADE-ANIM: $n line(s) write gateShadeGen outside holdGateShade's ++gateShadeGen"; bad=1; }

  # SHADE-BACK
  b=$(meth "$caf" onBackPressed | sed -E 's/^[[:space:]]+//')
  want=$(printf '%s\n' 'public void onBackPressed() {' 'if (gateShade != null && gateShade.getVisibility() == View.VISIBLE) closeGateShade();' '}')
  [ "$b" = "$want" ] || { echo "--- FAIL SHADE-BACK: onBackPressed is not exactly the shade's close"; printf '%s\n' "$b" | sed 's/^/      /'; bad=1; }

  # SHADE-NO-SYSTEM never the system shade
  x=$( [ -f "$src/GateShade.java" ] && code "$src/GateShade.java")
  for f in expandNotificationsPanel expandSettingsPanel EXPAND_STATUS_BAR; do
    need SHADE-NO-SYSTEM "$all" "$f" 0 || bad=1
    need SHADE-NO-SYSTEM "$x" "$f" 0 || bad=1
  done
  for f in StatusBarManager DISABLE_NONE statusbar; do
    need SHADE-NO-SYSTEM "$x" "$f" 0 || bad=1
    need SHADE-NO-SYSTEM "$bs" "$f" 0 || bad=1
    need SHADE-NO-SYSTEM "$gs" "$f" 0 || bad=1
    need SHADE-NO-SYSTEM "$(meth "$caf" openGateShade)" "$f" 0 || bad=1
    need SHADE-NO-SYSTEM "$(meth "$caf" prepareGateShade)" "$f" 0 || bad=1
    need SHADE-NO-SYSTEM "$(meth "$caf" settleGateShade)" "$f" 0 || bad=1
  done
  need SHADE-NO-SYSTEM "$all" 'DISABLE_EXPAND' 2 || bad=1
  need SHADE-NO-SYSTEM "$all" 'final int sbMask = android.app.StatusBarManager.DISABLE_EXPAND' 1 || bad=1
  need SHADE-NO-SYSTEM "$all" '? (android.app.StatusBarManager.DISABLE_EXPAND' 1 || bad=1

  # SHADE-PULL (NWP-20261206-30) SystemUI's pull at the gate: the receiver acts only in user 0 and only through
  # onGateShadePull, which asks GateShade.pullOpens of the foreground gate and opens by openGateShade (never by hand);
  # the manifest exports it only behind STATUS_BAR_SERVICE.
  x=$( [ -f "$src/GateShadePullReceiver.java" ] && code "$src/GateShadePullReceiver.java")
  need SHADE-PULL "$x" 'if (android.os.Process.myUserHandle().getIdentifier() != 0) return;' 1 || bad=1
  need SHADE-PULL "$x" 'ChooserActivity.onGateShadePull(phase, intent.getFloatExtra("dy", 0f), intent.getFloatExtra("vy", 0f),' 1 || bad=1
  need SHADE-PULL "$x" 'intent.getLongExtra("pull", -1L), intent.getIntExtra("seq", 0));' 1 || bad=1
  before SHADE-PULL "$x" 'getIdentifier() != 0) return;' 'ChooserActivity.onGateShadePull(' || bad=1
  b=$(meth "$caf" onGateShadePull)
  need SHADE-PULL "$b" 'final ChooserActivity g = sLiveGate;' 1 || bad=1
  need SHADE-PULL "$b" 'final String phase = GateShade.pullPhase(rawPhase);' 1 || bad=1
  need SHADE-PULL "$b" 'if (phase == null) return;' 1 || bad=1
  need SHADE-PULL "$b" 'g.runOnUiThread(() -> g.gateShadePull(phase, dy, vy, pull, seq, sLiveGate == g));' 1 || bad=1
  need SHADE-PULL "$b" 'setVisibility' 0 || bad=1
  # NWP-20261215-04: the streamed pull follows the finger by the band drag's own rules; a phase-less broadcast (the
  # older SystemUI) opens it at once through openGateShade; a start takes the shade only through prepareGateShade.
  b=$(meth "$caf" gateShadePull)
  need SHADE-PULL "$b" 'if (GateShade.pullOpens(foreground, gateShown, shadeOpen)) openGateShade();' 1 || bad=1
  need SHADE-PULL "$b" 'if (!GateShade.pullTakes(phase, pull, seq, shadePullId, shadePullSeq)) return;' 1 || bad=1
  need SHADE-PULL "$b" 'if (GateShade.pullOpens(foreground, gateShown, shadeOpen) && prepareGateShade()) {' 1 || bad=1
  need SHADE-PULL "$b" 'shadePullStartTy = gateShadePanel.getTranslationY();' 1 || bad=1
  need SHADE-PULL "$b" 'boolean live = shadePullGen == gateShadeGen && gateShadePanel != null && gateShadeScrim != null;' 1 || bad=1
  need SHADE-PULL "$b" 'float ty = GateShade.dragTranslation(shadePullStartTy, dy, h);' 1 || bad=1
  need SHADE-PULL "$b" 'settleGateShade(GateShade.releaseOpens(gateFormLocked,' 1 || bad=1
  need SHADE-PULL "$b" 'GateShade.dragFraction(h + gateShadePanel.getTranslationY(), h),' 1 || bad=1
  need SHADE-PULL "$b" 'h + gateShadePanel.getTranslationY(), vy, fling, dp(GateShade.FLING_MIN_TRAVEL_DP)));' 1 || bad=1
  need SHADE-PULL "$b" 'float fling = GateShade.FLING_DP_PER_S * getResources().getDisplayMetrics().density;' 1 || bad=1
  need SHADE-PULL "$b" 'float fling = ' 1 || bad=1
  need SHADE-PULL "$b" 'getScaledMinimumFlingVelocity' 0 || bad=1
  before SHADE-PULL "$b" 'float fling = GateShade.FLING_DP_PER_S' 'settleGateShade(GateShade.releaseOpens(gateFormLocked,' || bad=1
  need SHADE-PULL "$b" 'settleGateShade(false);' 1 || bad=1
  need SHADE-PULL "$b" 'setVisibility' 0 || bad=1
  before SHADE-PULL "$b" 'pullTakes(' 'prepareGateShade()' || bad=1
  x="$root/core/chooser/AndroidManifest.xml"
  if [ -f "$x" ]; then
    n=$(python3 - "$x" <<'PY'
import sys, xml.etree.ElementTree as E
A = '{http://schemas.android.com/apk/res/android}'
r = [c for c in E.parse(sys.argv[1]).getroot().iter('receiver') if c.get(A + 'name') == '.GateShadePullReceiver']
ok = len(r) == 1 and r[0].get(A + 'exported') == 'true' and r[0].get(A + 'permission') == 'android.permission.STATUS_BAR_SERVICE'
print('ok' if ok else 'bad %d' % len(r))
PY
)
    [ "$n" = ok ] || { echo "--- FAIL SHADE-PULL: the manifest's GateShadePullReceiver is not one exported receiver behind STATUS_BAR_SERVICE ($n)"; bad=1; }
  fi

  # SHADE-BRIGHTNESS (NWP-20270101-05) the display's brightness, SystemUI's curve and writes, caught, no value logged
  x="$src/AndroidManifest.xml"; [ -f "$x" ] || x="$root/core/chooser/AndroidManifest.xml"
  f=$(sed -e 's/<!--.*-->//' -e '/<!--/,/-->/d' "$x")
  need SHADE-BRIGHTNESS "$f" '<uses-permission android:name="android.permission.CONTROL_DISPLAY_BRIGHTNESS"/>' 1 || bad=1
  need SHADE-BRIGHTNESS "$f" 'CONTROL_DISPLAY_BRIGHTNESS' 1 || bad=1
  need SHADE-BRIGHTNESS "$bs" 'android.provider.Settings.System.putInt(getContentResolver(), android.provider.Settings.System.SCREEN_BRIGHTNESS_MODE, on ? 1 : 0);' 1 || bad=1
  need SHADE-BRIGHTNESS "$bs" 'putInt(' 1 || bad=1
  need SHADE-BRIGHTNESS "$bs" 'if (shadeReading) return;' 1 || bad=1
  need SHADE-BRIGHTNESS "$bs" 'shadeAuto = GateSwitch.style(new android.widget.Switch(this), GatePalette.active());' 1 || bad=1
  need SHADE-BRIGHTNESS "$bs" 'bLabel.setText(GateShade.BRIGHTNESS);' 1 || bad=1
  need SHADE-BRIGHTNESS "$bs" 'aLabel.setText(GateShade.AUTO);' 1 || bad=1
  need SHADE-BRIGHTNESS "$bs" 'shadeBrightness.setMax(GateShade.SLIDER_MAX);' 1 || bad=1
  n=$(printf '%s\n' "$all" | grep -cE 'putInt\([^;]*SCREEN_BRIGHTNESS([^_]|$)'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL SHADE-BRIGHTNESS: $n putInt(s) of SCREEN_BRIGHTNESS in ChooserActivity"; bad=1; }
  # the slider's listener: a user's move past the guard writes the temporary level; the release stores it
  printf '%s\n' "$bs" | perl -0ne 'exit(/public void onProgressChanged\(android\.widget\.SeekBar sb, int p, boolean fromUser\) \{\n\s*if \(!fromUser \|\| shadeReading\) return;\n\s*writeShadeBrightnessTemporary\(p\);\n\s*if \(!shadeTracking\) writeShadeBrightness\(p\);\n\s*\}/ ? 0 : 1)' \
    || { echo "--- FAIL SHADE-BRIGHTNESS: onProgressChanged does not write the temporary level past the fromUser guard only"; bad=1; }
  printf '%s\n' "$bs" | perl -0ne 'exit(/public void onStartTrackingTouch\(android\.widget\.SeekBar sb\) \{\n\s*shadeTracking = true;\n\s*\}/ ? 0 : 1)' \
    || { echo "--- FAIL SHADE-BRIGHTNESS: onStartTrackingTouch does not mark the finger"; bad=1; }
  printf '%s\n' "$bs" | perl -0ne 'exit(/public void onStopTrackingTouch\(android\.widget\.SeekBar sb\) \{\n\s*shadeTracking = false;\n\s*writeShadeBrightness\(sb\.getProgress\(\)\);\n\s*\}/ ? 0 : 1)' \
    || { echo "--- FAIL SHADE-BRIGHTNESS: onStopTrackingTouch does not store the level (setBrightness)"; bad=1; }
  need SHADE-BRIGHTNESS "$all" 'writeShadeBrightnessTemporary(' 2 || bad=1
  need SHADE-BRIGHTNESS "$all" 'writeShadeBrightness(' 3 || bad=1
  b=$(meth "$caf" writeShadeBrightnessTemporary)
  need SHADE-BRIGHTNESS "$b" '.setTemporaryBrightness(' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'getDisplay().getDisplayId(), GateShade.toLinear(bar, shadeBrightMin, shadeBrightMax));' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'try {' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'android.util.Log.w("NowhereChooser", "gate shade: brightness not written");' 1 || bad=1
  b=$(meth "$caf" writeShadeBrightness)
  need SHADE-BRIGHTNESS "$b" '.setBrightness(' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'getDisplay().getDisplayId(), GateShade.toLinear(bar, shadeBrightMin, shadeBrightMax));' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'try {' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'android.util.Log.w("NowhereChooser", "gate shade: brightness not written");' 1 || bad=1
  need SHADE-BRIGHTNESS "$all" '.setTemporaryBrightness(' 1 || bad=1
  need SHADE-BRIGHTNESS "$all" '.setBrightness(' 1 || bad=1
  # the read: BrightnessInfo through toBar; Auto from the mode; nothing written
  b=$(meth "$caf" readShadeBrightness)
  need SHADE-BRIGHTNESS "$b" 'info = getDisplay().getBrightnessInfo();' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightness.setProgress(GateShade.toBar(info.brightness, shadeBrightMin, shadeBrightMax));' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightMin = info.brightnessMinimum;' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightMax = info.brightnessMaximum;' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'SCREEN_BRIGHTNESS' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'android.provider.Settings.System.SCREEN_BRIGHTNESS_MODE, 0);' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeAuto.setChecked(mode == 1);' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'putInt(' 0 || bad=1
  need SHADE-BRIGHTNESS "$b" 'setBrightness(' 0 || bad=1
  need SHADE-BRIGHTNESS "$b" 'setTemporaryBrightness(' 0 || bad=1
  need SHADE-BRIGHTNESS "$b" 'android.util.Log.w("NowhereChooser", "gate shade: brightness not read");' 1 || bad=1
  before SHADE-BRIGHTNESS "$b" 'if (info == null) {' 'shadeReading = true;' || bad=1
  # the display listener: started by every open, by reflected field names in route order, then the timer
  b=$(meth "$caf" prepareGateShade)
  need SHADE-BRIGHTNESS "$b" 'listenShadeBrightness();' 1 || bad=1
  need SHADE-BRIGHTNESS "$all" 'listenShadeBrightness()' 2 || bad=1
  b=$(meth "$caf" listenShadeBrightness)
  need SHADE-BRIGHTNESS "$b" 'if (shadeBrightRx != null || shadeBrightPolling) return;' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" '.getField("EVENT_TYPE_DISPLAY_BRIGHTNESS").get(null)).longValue();' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" '.getField("PRIVATE_EVENT_FLAG_DISPLAY_BRIGHTNESS").get(null)).longValue();' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" '.getField("EVENT_FLAG_DISPLAY_CHANGED").get(null)).longValue();' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'android.hardware.display.DisplayManager.DisplayListener.class, android.os.Handler.class, long.class);' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'android.hardware.display.DisplayManager.DisplayListener.class, android.os.Handler.class, long.class, long.class);' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'reg.invoke(dm, rx, shadeBrightHandler, brightness);' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'reg.invoke(dm, rx, shadeBrightHandler, changed, brightness);' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightRx = rx;' 2 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightPolling = true;' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightHandler.postDelayed(shadeBrightTick, SHADE_BRIGHT_POLL_MS);' 1 || bad=1
  before SHADE-BRIGHTNESS "$b" '"EVENT_TYPE_DISPLAY_BRIGHTNESS"' '"PRIVATE_EVENT_FLAG_DISPLAY_BRIGHTNESS"' || bad=1
  before SHADE-BRIGHTNESS "$b" '"gate shade: brightness-route-a"' '"PRIVATE_EVENT_FLAG_DISPLAY_BRIGHTNESS"' || bad=1
  before SHADE-BRIGHTNESS "$b" '"gate shade: brightness-route-b"' 'shadeBrightPolling = true;' || bad=1
  before SHADE-BRIGHTNESS "$b" 'shadeBrightPolling = true;' '"gate shade: brightness-route-c"' || bad=1
  need SHADE-BRIGHTNESS "$b" 'if (d == null || id != d.getDisplayId()) return;' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'if (gateShade == null || gateShade.getVisibility() != View.VISIBLE || shadeTracking) return;' 1 || bad=1
  n=$(printf '%s\n' "$all" | grep -cE 'DisplayManager\.(PRIVATE_)?EVENT_(TYPE|FLAG)_DISPLAY_BRIGHTNESS'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL SHADE-BRIGHTNESS: $n line(s) name a DisplayManager brightness constant directly, not by reflection"; bad=1; }
  # the timer re-reads only on a VISIBLE shade with no finger on the bar, and ends with it
  printf '%s\n' "$all" | perl -0ne 'exit(/public void run\(\) \{\n\s*if \(!shadeBrightPolling\) return;\n\s*if \(gateShade == null \|\| gateShade\.getVisibility\(\) != View\.VISIBLE\) \{ stopShadeBrightness\(\); return; \}\n\s*if \(!shadeTracking\) readShadeBrightness\(\);\n\s*shadeBrightHandler\.postDelayed\(this, SHADE_BRIGHT_POLL_MS\);\n\s*\}/ ? 0 : 1)' \
    || { echo "--- FAIL SHADE-BRIGHTNESS: the brightness timer does not re-read only while the shade is VISIBLE and no finger holds the bar"; bad=1; }
  # the stop: the listener unregistered, the timer's state cleared before its callbacks are removed
  b=$(meth "$caf" stopShadeBrightness)
  need SHADE-BRIGHTNESS "$b" '.unregisterDisplayListener(shadeBrightRx);' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightRx = null;' 1 || bad=1
  need SHADE-BRIGHTNESS "$b" 'shadeBrightHandler.removeCallbacks(shadeBrightTick);' 1 || bad=1
  before SHADE-BRIGHTNESS "$b" 'shadeBrightPolling = false;' 'shadeBrightHandler.removeCallbacks(shadeBrightTick);' || bad=1
  b=$(meth "$caf" onDestroy)
  need SHADE-BRIGHTNESS "$b" 'stopShadeBrightness();' 1 || bad=1
  b=$(meth "$caf" settleGateShade)
  need SHADE-BRIGHTNESS "$b" 'gateShade.setVisibility(View.GONE); stopShadeBrightness();' 1 || bad=1
  need SHADE-BRIGHTNESS "$all" 'stopShadeBrightness();' 3 || bad=1
  n=$(for x in readShadeBrightness writeShadeBrightnessTemporary writeShadeBrightness listenShadeBrightness stopShadeBrightness; do
        meth "$caf" "$x"; done | grep -E 'Log\.[a-z]\(' | grep -c '+'); n=${n:-0}
  n2=$(printf '%s\n' "$bs" | grep -E 'Log\.[a-z]\(' | grep -c '+'); n=$((n + ${n2:-0}))
  [ "$n" = 0 ] || { echo "--- FAIL SHADE-BRIGHTNESS: $n log line(s) in the shade's brightness add a value"; bad=1; }

  # SHADE-TILES (NWP-20261225-14): the Wi-Fi and Airplane mode tiles, under the date and above Brightness
  need SHADE-TILES "$bs" 'panel.addView(tiles, tilesLp);' 1 || bad=1
  need SHADE-TILES "$all" 'panel.addView(tiles, ' 1 || bad=1
  before SHADE-TILES "$bs" 'panel.addView(date, ' 'panel.addView(tiles, ' || bad=1
  before SHADE-TILES "$bs" 'panel.addView(tiles, ' 'panel.addView(bLabel, ' || bad=1
  need SHADE-TILES "$bs" 'shadeWifiTile = shadeTile(GateShade.WIFI, shadeWifiSub);' 1 || bad=1
  need SHADE-TILES "$bs" 'shadeAirTile = shadeTile(GateAirplane.ROW, shadeAirSub);' 1 || bad=1
  need SHADE-TILES "$bs" 'LinearLayout.LayoutParams wifiLp = new LinearLayout.LayoutParams(0, WRAP, 1f);' 1 || bad=1
  need SHADE-TILES "$bs" 'LinearLayout.LayoutParams airLp = new LinearLayout.LayoutParams(0, WRAP, 1f);' 1 || bad=1
  need SHADE-TILES "$all" 'tiles.addView(' 2 || bad=1
  before SHADE-TILES "$bs" 'tiles.addView(shadeWifiTile, wifiLp);' 'tiles.addView(shadeAirTile, airLp);' || bad=1
  need SHADE-TILES "$bs" 'shadeWifiTile.setOnClickListener(v -> tapShadeWifi());' 1 || bad=1
  need SHADE-TILES "$bs" 'shadeAirTile.setOnClickListener(v -> tapShadeAirplane());' 1 || bad=1
  # the tile's look: palette roles, an accent fill only for a read of on
  b=$(meth "$caf" paintShadeTile)
  need SHADE-TILES "$b" 'boolean lit = Boolean.TRUE.equals(on);' 1 || bad=1
  need SHADE-TILES "$b" 'g.setColor(lit ? p.accent : p.chipBg);' 1 || bad=1
  need SHADE-TILES "$b" 'g.setStroke(Math.max(1, dp(1)), lit ? p.accent : p.chipLn);' 1 || bad=1
  # the arrow: an existing chevron, described Wi-Fi, the shade closed before the Wi-Fi screen
  need SHADE-TILES "$bs" 'android.widget.ImageView wifiArrow = gsIcon(R.drawable.ic_gate_chevron, pal.chevron);' 1 || bad=1
  need SHADE-TILES "$bs" 'wifiArrow.setContentDescription(GateShade.WIFI);' 1 || bad=1
  need SHADE-TILES "$bs" 'wifiArrow.setOnClickListener(v -> { closeGateShade(); setContentView(buildWifiScreen()); });' 1 || bad=1
  need SHADE-TILES "$bs" 'wifiArrow.setOnClickListener(' 1 || bad=1
  # each setter only inside its named Thread, and once in the file besides its declaration
  for t in 'tapShadeWifi|setGateWifi|nowhere-gate-wifi' 'tapShadeAirplane|setGateAirplane|nowhere-gate-airplane'; do
    g1=${t%%|*}; x=${t##*|}; g2=${t#*|}; g2=${g2%%|*}
    b=$(meth "$caf" "$g1")
    [ -n "$b" ] || { echo "--- FAIL SHADE-TILES: no $g1 in ChooserActivity"; bad=1; continue; }
    th=$(printf '%s\n' "$b" | awk -v n="$x" '/new Thread\(\(\) -> \{/ { buf = ""; on = 1 } on { buf = buf $0 "\n" } on && index($0, "}, \"" n "\").start();") { printf "%s", buf; exit }')
    need SHADE-TILES "$th" "final Boolean seen = $g2(want);" 1 || bad=1
    rest=$(printf '%s\n' "$b" | awk -v n="$x" '/new Thread\(\(\) -> \{/ { skip = 1 } !skip { print } skip && index($0, "}, \"" n "\").start();") { skip = 0 }')
    need SHADE-TILES "$rest" "$g2(" 0 || bad=1
    need SHADE-TILES "$all" "$g2(" 2 || bad=1
  done
  # the tiles show the READ value: the setters' results, never the tapped want
  need SHADE-TILES "$(meth "$caf" tapShadeWifi)" 'showShadeWifi(seen, raw);' 1 || bad=1
  need SHADE-TILES "$(meth "$caf" tapShadeAirplane)" 'showShadeAirplane(want, seen);' 1 || bad=1
  need SHADE-TILES "$(meth "$caf" tapShadeWifi)" 'final boolean want = !shadeWifiOn;' 1 || bad=1
  need SHADE-TILES "$(meth "$caf" tapShadeAirplane)" 'final boolean want = !shadeAirOn;' 1 || bad=1
  b=$(meth "$caf" showShadeWifi)
  for x in 'shadeWifiOn = seen;' 'shadeWifiSub.setText(GateShade.wifiSub(seen, raw));' 'shadeWifiTile.setEnabled(seen != null);' \
      'paintShadeTile(shadeWifiTile, seen);'; do
    need SHADE-TILES "$b" "$x" 1 || bad=1
  done
  b=$(meth "$caf" showShadeAirplane)
  for x in 'shadeAirOn = seen;' 'shadeAirSub.setText(GateShade.airplaneSub(want, seen));' 'shadeAirTile.setEnabled(seen != null);' \
      'paintShadeTile(shadeAirTile, seen);' 'shadeAirLine.setVisibility(Boolean.TRUE.equals(seen) ? View.VISIBLE : View.GONE);'; do
    need SHADE-TILES "$b" "$x" 1 || bad=1
  done
  need SHADE-TILES "$all" 'shadeWifiOn = ' 1 || bad=1
  need SHADE-TILES "$all" 'shadeAirOn = ' 1 || bad=1
  n=$(printf '%s\n' "$all" | grep -cE 'showShadeWifi\(want|showShadeWifi\(!|shade(Wifi|Air)On = (want|!)|paintShadeTile\(shade[A-Za-z]+, (want|!)|shadeAirLine\.setVisibility\([^)]*want'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL SHADE-TILES: $n line(s) set a tile from the tapped value"; bad=1; }
  # the offline-session line: GONE at build, and its one other visibility follows the read
  need SHADE-TILES "$bs" 'shadeAirLine.setText(GateAirplane.SUB);' 1 || bad=1
  need SHADE-TILES "$bs" 'shadeAirLine.setVisibility(View.GONE);' 1 || bad=1
  need SHADE-TILES "$all" 'shadeAirLine.setVisibility(' 2 || bad=1
  # setWifiEnabled: inside setGateWifi's try, and nowhere new outside buildWifiScreen
  b=$(meth "$caf" setGateWifi)
  printf '%s\n' "$b" | perl -0ne 'exit(/try \{[^}]*wrote = wm\.setWifiEnabled\(want\);\n\s*\} catch \(Throwable t\) \{/s ? 0 : 1)' \
    || { echo "--- FAIL SHADE-TILES: setGateWifi does not call setWifiEnabled(want) inside its try"; bad=1; }
  need SHADE-TILES "$b" 'setWifiEnabled(' 1 || bad=1
  need SHADE-TILES "$b" 'if (!wrote || GateShade.wifiSettled(want, seen, android.os.SystemClock.elapsedRealtime() - t0)) break;' 1 || bad=1
  need SHADE-TILES "$(meth "$caf" scanWifi)" 'setWifiEnabled(true);' 1 || bad=1
  need SHADE-TILES "$all" 'wm.setWifiEnabled(true);' 2 || bad=1
  need SHADE-TILES "$all" 'setWifiEnabled(' 3 || bad=1
  # every open reads the tiles; the name lands only while the shade is VISIBLE and nothing newer came
  need SHADE-TILES "$(meth "$caf" prepareGateShade)" 'readShadeTiles();' 1 || bad=1
  need SHADE-TILES "$(meth "$caf" readShadeTiles)" 'if (Boolean.TRUE.equals(wifi)) readShadeWifiName(gen);' 1 || bad=1
  b=$(meth "$caf" readShadeWifiName)
  need SHADE-TILES "$b" 'final String raw = readConnectedSsid();' 1 || bad=1
  need SHADE-TILES "$b" 'if (gen != shadeNameGen || gateShade == null || gateShade.getVisibility() != View.VISIBLE) return;' 1 || bad=1
  need SHADE-TILES "$b" '}, "nowhere-gate-shade-wifiname").start();' 1 || bad=1
  b=$(meth "$caf" readConnectedSsid)
  need SHADE-TILES "$b" '} catch (RuntimeException e) {' 1 || bad=1
  # no log names a network
  # SHADE-WIFI-FOLLOW (RF-001): airplane mode moves the Wi-Fi radio by itself, so the Wi-Fi tile follows each
  # WIFI_STATE_CHANGED broadcast while the shade is VISIBLE and the tile's own write does not run
  need SHADE-WIFI-FOLLOW "$(meth "$caf" prepareGateShade)" 'listenShadeWifi();' 1 || bad=1
  b=$(meth "$caf" listenShadeWifi)
  need SHADE-WIFI-FOLLOW "$b" 'if (shadeWifiRx != null) return;' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'if (i == null || isInitialStickyBroadcast()) return;' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'onShadeWifiState(i.getIntExtra(android.net.wifi.WifiManager.EXTRA_WIFI_STATE,' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'new android.content.IntentFilter(android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION),' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'registerReceiver(shadeWifiRx,' 1 || bad=1
  b=$(meth "$caf" onShadeWifiState)
  need SHADE-WIFI-FOLLOW "$b" 'if (shadeWifiTile == null) return;' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'if (!shadeWifi.hear(state)) return;' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'shadeWifi.running()' 0 || bad=1
  printf '%s\n' "$b" | perl -0ne 'exit(/if \(!shadeWifi\.hear\(state\)\) return;\n\s*if \(gateShade == null \|\| gateShade\.getVisibility\(\) != View\.VISIBLE\) return;/ ? 0 : 1)' \
    || { echo "--- FAIL SHADE-WIFI-FOLLOW: onShadeWifiState does not give the write each broadcast before its visibility check"; bad=1; }
  need SHADE-WIFI-FOLLOW "$b" 'if (gateShade == null || gateShade.getVisibility() != View.VISIBLE) return;' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'final int gen = ++shadeNameGen;' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'final Boolean wifi = GateShade.wifiFromState(state);' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'showShadeWifi(wifi, null);' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'if (Boolean.TRUE.equals(wifi)) readShadeWifiName(gen);' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$all" 'onShadeWifiState(' 2 || bad=1
  # the write keeps the newest broadcast and its end shows it (GateShade.WifiWrite; C-SHADE-WIFIWRITE runs it)
  b=$(meth "$caf" tapShadeWifi)
  need SHADE-WIFI-FOLLOW "$b" 'if (shadeWifiOn == null || shadeWifi.running()) return;' 1 || bad=1
  need SHADE-WIFI-FOLLOW "$b" 'shadeWifi.begin();' 1 || bad=1
  printf '%s\n' "$b" | perl -0ne 'exit(/runOnUiThread\(\(\) -> \{\n\s*if \(!shadeWifi\.heardDuringWrite\(\)\) \{\n\s*shadeWifi\.end\(seen\);\n\s*showShadeWifi\(seen, raw\);\n\s*return;\n\s*\}\n\s*final Boolean now = shadeWifi\.end\(seen\);\n\s*final int gen = \+\+shadeNameGen;\n\s*showShadeWifi\(now, null\);\n\s*if \(Boolean\.TRUE\.equals\(now\)\) readShadeWifiName\(gen\);\n\s*\}\);/ ? 0 : 1)' \
    || { echo "--- FAIL SHADE-WIFI-FOLLOW: the Wi-Fi write's end does not show the broadcast it kept"; bad=1; }
  need SHADE-WIFI-FOLLOW "$all" 'shadeWifi.end(' 2 || bad=1
  need SHADE-WIFI-FOLLOW "$all" 'shadeWifi.begin(' 1 || bad=1
  b=$(meth "$caf" onDestroy)
  need SHADE-WIFI-FOLLOW "$b" 'try { unregisterReceiver(shadeWifiRx); } catch (Exception ignored) {}' 1 || bad=1

  n=$(for x in readShadeTiles readShadeWifiName listenShadeWifi onShadeWifiState tapShadeWifi tapShadeAirplane showShadeWifi showShadeAirplane setGateWifi readConnectedSsid; do
        meth "$caf" "$x"; done | grep -E 'Log\.[a-z]\(' | grep -ciE '(^|[^a-z])(raw|ssid|name|info)([^a-z]|$)'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL SHADE-TILES: $n log line(s) in the tiles' code name a network"; bad=1; }

  # F1 GateFonts' fallback
  if [ -f "$src/GateFonts.java" ]; then
    f=$(code "$src/GateFonts.java")
    need F1 "$f" 'return Typeface.create(Typeface.SANS_SERIF, w, false);' 1 || bad=1
    need F1 "$f" 'Log.w("NowhereChooser", "gate font " + name, e);' 1 || bad=1
    need F1 "$f" 'int id = c.getResources().getIdentifier(name, "font", c.getPackageName());' 1 || bad=1
  else echo "--- FAIL F1: GateFonts.java does not exist"; bad=1
  fi

  # P1 no colour literal
  n=$(grep -cE "$FORBIDDEN" "$ca"); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL P1: $n line(s) of ChooserActivity hold a colour literal"; bad=1; }
  for f in GateClock GateFonts GateTroubleSheet GateShade; do
    [ -f "$src/$f.java" ] || continue
    n=$(grep -cE "$FORBIDDEN" "$src/$f.java"); n=${n:-0}
    [ "$n" = 0 ] || { echo "--- FAIL P1: $n line(s) of $f hold a colour literal"; bad=1; }
  done
  rm -f "$caf"
  [ "$bad" -eq 0 ]
}

# check_all <src dir> -> 0 when the cases and every pin pass, 1 when one fails, 3 when the cases did not compile.
check_all() {
  local rc
  cases "$1"; rc=$?
  [ "$rc" -eq 3 ] && { echo "  the B3 classes or the cases did not compile"; return 3; }
  pins "$1" || rc=1
  return "$rc"
}

echo "== the B3 gate: GateClock, GateFonts, GateTroubleSheet, the B3 roles, ChooserActivity's wiring"
out=$(check_all "$SRC"); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAILED"; exit 1; }
echo "ok: cases + pins K1-K2 C1-C3 T1-T4 O1 E1-E3 F1 P1 B3-EMERGENCY-RESUME FIT B3-SCREENOFF-TROUBLE B3-SCREENOFF-RESTORE B3-RESTORE-GENERATION B3-TOUCH SHADE-TOPBAR SHADE-ROUND SHADE-ORDER SHADE-ROUTE SHADE-OPEN SHADE-CLOSE SHADE-DRAG SHADE-SETTLE SHADE-ANIM SHADE-BACK SHADE-NO-SYSTEM SHADE-BRIGHTNESS SHADE-TILES SHADE-WIFI-FOLLOW SHADE-PULL"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its own assertion; a mutant that does not apply or compile is a failure)"
# mut <label> <file basename> <the assertion(s) that must convict it, ';'-separated: each must fail> <perl-expr>
mut() {
  local d rc out want miss="" orig="$SRC/$2"
  total=$((total+1))
  d=$(mktemp -d -p "$W") || return 1
  cp "$SRC"/*.java "$d/"
  # NWP-20270101-05: the manifest too, so a mutant can take a line out of it (pins read $d's copy before the tree's)
  cp "$root/core/chooser/AndroidManifest.xml" "$d/"
  [ "$2" = AndroidManifest.xml ] && orig="$root/core/chooser/AndroidManifest.xml"
  if ! perl -0pi -e "$4" "$d/$2"; then echo "  ERROR     $1 -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$d/$2"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(check_all "$d" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  local IFS=';'
  for want in $3; do
    case "$out" in *"--- FAIL $want"*) ;; *) miss="$miss '$want'" ;; esac
  done
  [ -z "$miss" ] && { echo "  convicted $1 -- FAIL $3"; return 0; }
  echo "  WRONG     $1 -- it failed, but not on$miss:"; printf '%s\n' "$out" | grep -F -- '--- FAIL' | head -3
  return 1
}
fails=0 total=0
mut "X1 minutes' setFormat24Hour dropped"        GateClock.java        "C-CLOCK-MINUTES"   's/(t\.setFormat12Hour\(MINUTE\);\n)\s*t\.setFormat24Hour\(MINUTE\);\n/$1/' || fails=$((fails+1))
mut "X2 the date skeleton without the weekday"  GateClock.java        "C-CLOCK-SKELETON"  's/DATE_SKELETON = "EEEEMMMMd";/DATE_SKELETON = "MMMMd";/' || fails=$((fails+1))
mut "X3 Restore offered with multi-device off"   GateTroubleSheet.java "C-TROUBLE-OFF"     's/if \(multiDevice\) options\.add/options.add/' || fails=$((fails+1))
mut "X4 the two options swapped"                 GateTroubleSheet.java "C-TROUBLE-ON"      's/(\s+options\.add\(new PopupSheet\.Option\(FORGOT,[^\n]*)(\n\s+if \(multiDevice\)[^\n]*)/$2$1/' || fails=$((fails+1))
mut "X5 troubleLink out of lockGateForm"         ChooserActivity.java  "T1"                's/toggle, gear, troubleLink,/toggle, gear,/' || fails=$((fails+1))
mut "X6 troubleLink shown in resume"             ChooserActivity.java  "T2"                's/troubleLink\.setVisibility\(View\.GONE\);/troubleLink.setVisibility(View.VISIBLE);/' || fails=$((fails+1))
mut "X7 a colour literal in onCreate"            ChooserActivity.java  "P1"                's/footer\.setTextColor\(pal\.footnote\);/footer.setTextColor(0xFF7E8C99);/' || fails=$((fails+1))
mut "X8 LIGHT footnote 0xFF9AA0A6"               GatePalette.java      "C-CONTRAST footnote" 's/(footnote\s*= light \? )0xFF5C6570/${1}0xFF9AA0A6/' || fails=$((fails+1))
mut "X9 no ownerGlyph on the gate"               ChooserActivity.java  "O1"                's/\n\s*ownerGlyph = new OwnerGlyphView\(this, pal\.glyph[^\n]*//' || fails=$((fails+1))
mut "X10 no Emergency call on the gate"          ChooserActivity.java  "E1"                's/\n\s*bottomRow\.addView\(emerg, [^\n]*//' || fails=$((fails+1))
mut "X11 the date clock reads resumeName"        ChooserActivity.java  "K2"                's/(dateLp\.topMargin = spPx\(sizes\.dateTopSp\);)/$1\n        if (resumeName != null) date.setContentDescription(resumeName);/' || fails=$((fails+1))
mut "X12 troubleSheet not dismissed"             ChooserActivity.java  "B3-SCREENOFF-TROUBLE" 's/\n\s*if \(troubleSheet != null\) \{ troubleSheet\.dismiss\(\); troubleSheet = null; \}//' || fails=$((fails+1))
mut "X13 restorePicker not dismissed"            ChooserActivity.java  "B3-SCREENOFF-RESTORE" 's/\n\s*if \(restorePicker != null\) \{ restorePicker\.dismiss\(\); restorePicker = null; \}//' || fails=$((fails+1))
mut "X14 the restore callback's guard removed"   ChooserActivity.java  "B3-RESTORE-GENERATION" 's/\n\s*if \(surfaceGen != gateSurfaceGen\) return;[^\n]*//' || fails=$((fails+1))
mut "X15 the bottom row assigned to footerView"  ChooserActivity.java  "B3-EMERGENCY-RESUME" 's/footerView = footer;/footerView = bottomRow;/' || fails=$((fails+1))
mut "X16 counted only when a sheet is open"      ChooserActivity.java  "B3-RESTORE-GENERATION" 's/(private void closeScreenOffSurfaces\(\) \{.*?)\n(\s*)gateSurfaceGen\+\+;/$1\n$2if (troubleSheet != null || restorePicker != null) gateSurfaceGen++;/s' || fails=$((fails+1))
mut "X17 GateFonts falls back to null"           GateFonts.java        "C-FONTS-FALLBACK"  's/return Typeface\.create\(Typeface\.SANS_SERIF, w, false\);/return null;/' || fails=$((fails+1))
mut "X18 the Forgot index runs pickRestoreDevice" ChooserActivity.java "T4"                's/(if \(i == GateTroubleSheet\.)FORGOT_INDEX(\) \{)(.*?)(\} else if \(i == GateTroubleSheet\.)RESTORE_INDEX/${1}RESTORE_INDEX$2$3${4}FORGOT_INDEX/s' || fails=$((fails+1))
mut "X19 the shade's buttons back to 28dp views" ChooserActivity.java "B3-TOUCH"          's/disc\.addView\(control, new android\.widget\.FrameLayout\.LayoutParams\(dp\(44\), dp\(44\), Gravity\.CENTER\)\);/disc.addView(control, new android.widget.FrameLayout.LayoutParams(dp(28), dp(28), Gravity.CENTER));/' || fails=$((fails+1))
mut "X20 the sun/moon's 8dp as margins"          ChooserActivity.java  "B3-TOUCH"          's/\n(\s*)lookGlyph\.setPadding\(dp\(8\), dp\(8\), dp\(8\), dp\(8\)\);/\n$1LinearLayout.LayoutParams lookLp = new LinearLayout.LayoutParams(dp(28), dp(28));\n$1lookLp.leftMargin = dp(8);\n$1lookLp.rightMargin = dp(8);/' || fails=$((fails+1))
mut "X21 LookGlyphView draws over its padding"  ChooserActivity.java  "B3-TOUCH"          's/int w = getWidth\(\) - getPaddingLeft\(\) - getPaddingRight\(\), h = getHeight\(\) - getPaddingTop\(\) - getPaddingBottom\(\);/int w = getWidth(), h = getHeight();/' || fails=$((fails+1))
# NWP-20261220-23: the clock block and the bottom line; the clock's mutants rewritten for option B by NWP-20261202-46.
mut "M1 Emergency call a fixed 44dp tall"        ChooserActivity.java  "E2"                's/bottomRow\.addView\(emerg, new LinearLayout\.LayoutParams\(WRAP, WRAP\)\);/bottomRow.addView(emerg, new LinearLayout.LayoutParams(WRAP, dp(44)));/' || fails=$((fails+1))
mut "M2 Emergency call ellipsized"               ChooserActivity.java  "E2"                's/(\n(\s*)emerg\.setSingleLine\(true\);)/$1\n$2emerg.setEllipsize(android.text.TextUtils.TruncateAt.END);/' || fails=$((fails+1))
mut "M3 the footnote single-line"                ChooserActivity.java  "E3"                's/(\n(\s*)footerView = footer;)/\n$2footer.setSingleLine(true);$1/' || fails=$((fails+1))
mut "M4 the date above the minutes"              ChooserActivity.java  "C1"                's/(\n\s*block\.addView\(minutes, [^\n]*)(\n\s*android\.widget\.TextClock date = [^\n]*\n\s*clockDateLine[^\n]*\n\s*LinearLayout\.LayoutParams dateLp[^\n]*\n\s*dateLp\.topMargin[^\n]*\n\s*block\.addView\(date, dateLp\);)/$2$1/' || fails=$((fails+1))
mut "M5 the tagline above the clock"             ChooserActivity.java  "C2"                's/clockBlock\.addView\(sub, subLp\);/clockBlock.addView(sub, 0, subLp);/' || fails=$((fails+1))
mut "M6 a colour literal on the date"            ChooserActivity.java  "P1"                's/clockDateLine\(date, pal\.secondary, sizes\);/clockDateLine(date, 0xFFA7B3BF, sizes);/' || fails=$((fails+1))
mut "M7 the digits back to 140sp"                GateClock.java        "C-CLOCK-METRICS"   's/DIGIT_SP = 120f;/DIGIT_SP = 140f;/' || fails=$((fails+1))
mut "M8 the minutes back in a row with a gap"     ChooserActivity.java  "C1"                's/block\.addView\(minutes, minutesLp\);/LinearLayout minutesRow = new LinearLayout(this);\n        minutesRow.addView(minutes, new LinearLayout.LayoutParams(WRAP, WRAP));\n        block.addView(minutesRow, minutesLp);/' || fails=$((fails+1))
mut "M9 the hour unpadded under 12-hour"        GateClock.java        "C-CLOCK-CONSTANTS" 's/HOUR_12 = "hh";/HOUR_12 = "h";/' || fails=$((fails+1))
mut "M11 the date's pattern from a fixed locale" GateClock.java        "C-CLOCK-DATE fr_FR" 's/getBestDateTimePattern\(Locale\.getDefault\(\), DATE_SKELETON\)/getBestDateTimePattern(Locale.US, DATE_SKELETON)/' || fails=$((fails+1))
mut "M12 a gap back between hour and minutes"   GateClock.java        "C3"                's/(static final float LINE_HEIGHT_SP = [^\n]*\n)/$1    static final float GAP_SP = DIGIT_SP \/ 6f;\n/' || fails=$((fails+1))
# NWP-20261202-55: the 140sp clock kept the date where it sat at 96sp; NWP-20261224-08: the 120sp clock keeps it there,
# with the wordmark-to-hour and minutes-to-date gaps equal and the hour-to-minutes gap double the 140sp build's.
mut "M13 the minutes not pulled up"            ChooserActivity.java  "C1"                's/\n\s*minutesLp\.topMargin = -spPx\(sizes\.minutesPullSp\);//' || fails=$((fails+1))
mut "M14 the 56dp top padding back"            ChooserActivity.java  "C1"                's/block\.setPadding\(dp\(28\), spPx\(sizes\.clockTopSp\), dp\(28\), 0\);/block.setPadding(dp(28), dp(56), dp(28), 0);/' || fails=$((fails+1))
mut "M15 the minutes' pull halved"             GateClock.java        "C-CLOCK-DOUBLE"    's/MINUTES_PULL_SP = DIGIT_SP \* 0\.192f;/MINUTES_PULL_SP = DIGIT_SP * 0.096f;/' || fails=$((fails+1))
mut "M16 the pull back to 0.37"                GateClock.java        "C-CLOCK-DOUBLE"    's/MINUTES_PULL_SP = DIGIT_SP \* 0\.192f;/MINUTES_PULL_SP = DIGIT_SP * 0.37f;/' || fails=$((fails+1))
mut "M17 the pull 0.37 x 2"                    GateClock.java        "C-CLOCK-DOUBLE"    's/MINUTES_PULL_SP = DIGIT_SP \* 0\.192f;/MINUTES_PULL_SP = DIGIT_SP * 0.37f * 2f;/' || fails=$((fails+1))
mut "M18 CLOCK_TOP_SP set to 0"                GateClock.java        "C-CLOCK-EVEN;C-CLOCK-DATETOP" 's/static final float CLOCK_TOP_SP = [^;]*;/static final float CLOCK_TOP_SP = 0f;/' || fails=$((fails+1))
mut "M19 DATE_INK_TOP_SP plus 2"               GateClock.java        "C-CLOCK-FONT"      's/DATE_INK_TOP_SP = 5\.706f;/DATE_INK_TOP_SP = 5.706f + 2f;/' || fails=$((fails+1))
mut "M20 DATE_TOP_SP back to 6"                GateClock.java        "C-CLOCK-EVEN"      's/static final float DATE_TOP_SP = [^;]*;/static final float DATE_TOP_SP = 6f;/' || fails=$((fails+1))
mut "M21 the block's top padding back to 0"    ChooserActivity.java  "C1"                's/block\.setPadding\(dp\(28\), spPx\(sizes\.clockTopSp\), dp\(28\), 0\);/block.setPadding(dp(28), 0, dp(28), 0);/' || fails=$((fails+1))
mut "M22 the date's margin back to dp(6)"      ChooserActivity.java  "C1"                's/dateLp\.topMargin = spPx\(sizes\.dateTopSp\);/dateLp.topMargin = dp(6);/' || fails=$((fails+1))
# NWP-20270106-07: the block scales with the screen's width, with a cap and a bound from the height.
mut "SC-M1 the width ignored"                      GateClock.java        "C-CLOCK-SCALE;C-CLOCK-CAP" 's/float k = Math\.min\(widthDp, CAP_WIDTH_DP\) \/ REF_WIDTH_DP;/float k = 1f;/' || fails=$((fails+1))
mut "SC-M2 the cap dropped"                        GateClock.java        "C-CLOCK-CAP 840"   's/Math\.min\(widthDp, CAP_WIDTH_DP\) \/ REF_WIDTH_DP/widthDp \/ REF_WIDTH_DP/' || fails=$((fails+1))
mut "SC-M3 the height bound dropped"               GateClock.java        "C-CLOCK-SHORT height" 's/\n\s*k = Math\.min\(k, BLOCK_HEIGHT_SHARE[^\n]*//' || fails=$((fails+1))
mut "SC-M4 dpPerSp left out of the bound"          GateClock.java        "C-CLOCK-SHORT font" 's/\(DATE_VIEW_TOP_SP \* dpPerSp\)/DATE_VIEW_TOP_SP/' || fails=$((fails+1))
mut "SC-M5 width and height swapped at the call"   ChooserActivity.java  "C1"                's/GateClock\.sizes\(cfg\.screenWidthDp, cfg\.screenHeightDp, /GateClock.sizes(cfg.screenHeightDp, cfg.screenWidthDp, /' || fails=$((fails+1))
mut "SC-M6 the font scale passed for dpPerSp"      ChooserActivity.java  "C1"                's/cfg\.screenHeightDp, dpPerSp\)/cfg.screenHeightDp, cfg.fontScale)/' || fails=$((fails+1))
mut "SC-M7 the date's size not scaled"             GateClock.java        "C-CLOCK-SCALE"     's/dateSp = DATE_SP \* k;/dateSp = DATE_SP;/' || fails=$((fails+1))
mut "SC-M8 the pull not scaled"                    GateClock.java        "C-CLOCK-SCALE;C-CLOCK-DOUBLE 448" 's/minutesPullSp = MINUTES_PULL_SP \* k;/minutesPullSp = MINUTES_PULL_SP;/' || fails=$((fails+1))
mut "SC-M9 the wordmark's offset scaled with k"    GateClock.java        "C-CLOCK-EVEN 448"  's/SCALED_DIFF_SP \* k - WORDMARK_BASELINE_ABOVE_SP;/(SCALED_DIFF_SP - WORDMARK_BASELINE_ABOVE_SP) * k;/' || fails=$((fails+1))
mut "SC-M10 clockDigits back to the constant"      ChooserActivity.java  "C3"                's/COMPLEX_UNIT_SP, sizes\.digitSp\);/COMPLEX_UNIT_SP, GateClock.DIGIT_SP);/' || fails=$((fails+1))
mut "SC-M11 the digits' size in px"                ChooserActivity.java  "C3"                's/COMPLEX_UNIT_SP, sizes\.digitSp\);/COMPLEX_UNIT_PX, sizes.digitSp);/' || fails=$((fails+1))
mut "SC-M12 the date's size back to 15"            ChooserActivity.java  "C3"                's/COMPLEX_UNIT_SP, sizes\.dateSp\);/COMPLEX_UNIT_SP, 15);/' || fails=$((fails+1))
mut "SC-M13 the top padding goes negative"         GateClock.java        "C-CLOCK-FLOOR"     's/Math\.max\(0f, \(sum \+ diff\) \/ 2f\);/(sum + diff) \/ 2f;/' || fails=$((fails+1))
mut "SC-M14 junk input not refused"                GateClock.java        "C-CLOCK-JUNK"      's/\n\s*if \(!positive\(widthDp\)[^\n]*//' || fails=$((fails+1))
# NWP-20270101-18: the two-item rows stack when they do not fit; the bottom line sits under the scroll.
mut "FIT-M1 stacks always false"                 GateFit.java          "C-FIT over"        's/return startW \+ endW > availW;/return false;/' || fails=$((fails+1))
mut "FIT-M2 a row that just fits stacks"         GateFit.java          "C-FIT fits"        's/startW \+ endW > availW/startW + endW >= availW/' || fails=$((fails+1))
mut "FIT-M3 bottomRow back into gateRoot"        ChooserActivity.java  "FIT"               's/\n\s*gateColumn\.addView\(bottomRow, [^\n]*//; s/(\n(\s*)bottomRow\.addView\(emerg, [^\n]*)/$1\n$2gateRoot.addView(bottomRow, new LinearLayout.LayoutParams(MATCH, WRAP));/' || fails=$((fails+1))
mut "FIT-M4 linkRow a plain LinearLayout"        ChooserActivity.java  "FIT"               's/LinearLayout linkRow = new FitRow\(this\);/LinearLayout linkRow = new LinearLayout(this);/' || fails=$((fails+1))
mut "FIT-M5 onMeasure never sets VERTICAL"       ChooserActivity.java  "FIT"               's/int want = stack \? LinearLayout\.VERTICAL : LinearLayout\.HORIZONTAL;/int want = LinearLayout.HORIZONTAL;/' || fails=$((fails+1))
mut "M10 Emergency call wraps to two lines"      ChooserActivity.java  "E2"                's/\n\s*emerg\.setSingleLine\(true\);//' || fails=$((fails+1))
# NWP-20261224-07: the gate shade (docs/product-decisions.md 2026-12-03).
mut "SHADE-M1 a control left in the top bar"     ChooserActivity.java  "SHADE-TOPBAR"      's/(\n(\s*)topBar\.addView\(title, titleLp\);)/$1\n$2topBar.addView(new View(this), new LinearLayout.LayoutParams(dp(44), dp(44)));/' || fails=$((fails+1))
mut "SHADE-M2 owner before look in the shade"    ChooserActivity.java  "SHADE-ORDER"       's/(\n\s*shadeRow\.addView\(lookCell, [^\n]*)(\n\s*shadeRow\.addView\(shadeCell\(ownerGlyph, [^\n]*)/$2$1/' || fails=$((fails+1))
mut "SHADE-M3 the 58dp minimum dropped"          ChooserActivity.java  "SHADE-TOPBAR"      's/\n\s*topBar\.setMinimumHeight\(dp\(58\)\);//' || fails=$((fails+1))
mut "SHADE-M4 the open start ignores mayOpen"    ChooserActivity.java  "SHADE-OPEN"        's/\n\s*if \(!GateShade\.mayOpen\(gateFormLocked\)\) return false;//' || fails=$((fails+1))
mut "SHADE-M5 lockGateForm leaves the shade open" ChooserActivity.java "SHADE-CLOSE"       's/\n\s*if \(lock\) closeGateShade\(\);//' || fails=$((fails+1))
mut "SHADE-M6 a screen-off leaves the shade open" ChooserActivity.java "SHADE-CLOSE"       's/\n\s*closeGateShade\(\); \/\/ NWP-20261224-07: a screen-off[^\n]*//' || fails=$((fails+1))
mut "SHADE-M7 the shade expands the system shade" ChooserActivity.java "SHADE-NO-SYSTEM"   's/(\n(\s*)gateShade\.bringToFront\(\);)/$1\n$2((android.app.StatusBarManager) getSystemService("statusbar")).expandNotificationsPanel();/' || fails=$((fails+1))
mut "SHADE-M8 DISABLE_EXPAND out of the boot mask" ChooserActivity.java "SHADE-NO-SYSTEM"   's/(final int sbMask = )android\.app\.StatusBarManager\.DISABLE_EXPAND\n\s*\| /$1/' || fails=$((fails+1))
mut "SHADE-M9 toLinear unclamped (below min)"    GateShade.java        "C-SHADE-GAMMA clamp" 's/int b = Math\.max\(0, Math\.min\(SLIDER_MAX, bar\)\);/int b = bar;/' || fails=$((fails+1))
mut "SHADE-M10 Auto writes SCREEN_BRIGHTNESS"    ChooserActivity.java  "SHADE-BRIGHTNESS"  's/Settings\.System\.SCREEN_BRIGHTNESS_MODE, on \? 1 : 0\)/Settings.System.SCREEN_BRIGHTNESS, on ? 1 : 0)/' || fails=$((fails+1))
# NWP-20270101-05: the bar on the display's brightness, SystemUI's curve and writes.
mut "BRIGHT-M1 toBar linear"                      GateShade.java        "C-SHADE-GAMMA knee" 's/double g = x <= 1f \? Math\.sqrt\(x\) \* GAMMA_R : GAMMA_A \* Math\.log\(x - GAMMA_B\) \+ GAMMA_C;/double g = norm;/' || fails=$((fails+1))
mut "BRIGHT-M2 toLinear without the exp branch"   GateShade.java        "C-SHADE-GAMMA trip" 's/double y = x <= GAMMA_R \? \(x \/ GAMMA_R\) \* \(x \/ GAMMA_R\) : Math\.exp\(\(x - GAMMA_C\) \/ GAMMA_A\) \+ GAMMA_B;/double y = (x \/ GAMMA_R) * (x \/ GAMMA_R);/' || fails=$((fails+1))
mut "BRIGHT-M3 the read back on SCREEN_BRIGHTNESS" ChooserActivity.java "SHADE-BRIGHTNESS"  's/GateShade\.toBar\(info\.brightness, shadeBrightMin, shadeBrightMax\)/GateShade.toBar(android.provider.Settings.System.getInt(getContentResolver(), android.provider.Settings.System.SCREEN_BRIGHTNESS, 128) \/ 255f, 0f, 1f)/' || fails=$((fails+1))
mut "BRIGHT-M4 the release stores nothing"        ChooserActivity.java  "SHADE-BRIGHTNESS"  's/(shadeTracking = false;)\n\s*writeShadeBrightness\(sb\.getProgress\(\)\);/$1/' || fails=$((fails+1))
mut "BRIGHT-M5 the manifest line removed"         AndroidManifest.xml   "SHADE-BRIGHTNESS"  's/\n\s*<uses-permission android:name="android\.permission\.CONTROL_DISPLAY_BRIGHTNESS"\/>//' || fails=$((fails+1))
mut "BRIGHT-M6 a non-user change writes"          ChooserActivity.java  "SHADE-BRIGHTNESS"  's/if \(!fromUser \|\| shadeReading\) return;\n(\s*)writeShadeBrightnessTemporary\(p\);/if (shadeReading) return;\n${1}writeShadeBrightnessTemporary(p);/' || fails=$((fails+1))
mut "BRIGHT-M7 the display listener never unregistered" ChooserActivity.java "SHADE-BRIGHTNESS" 's/\n\s*getSystemService\(android\.hardware\.display\.DisplayManager\.class\)\.unregisterDisplayListener\(shadeBrightRx\);//' || fails=$((fails+1))
mut "BRIGHT-M8 route a's field name dropped"      ChooserActivity.java  "SHADE-BRIGHTNESS"  's/\.getField\("EVENT_TYPE_DISPLAY_BRIGHTNESS"\)/.getField("EVENT_FLAG_DISPLAY_CHANGED")/' || fails=$((fails+1))
mut "BRIGHT-M9 route b's method a three-argument one" ChooserActivity.java "SHADE-BRIGHTNESS" 's/android\.os\.Handler\.class, long\.class, long\.class\);/android.os.Handler.class, long.class);/; s/reg\.invoke\(dm, rx, shadeBrightHandler, changed, brightness\);/reg.invoke(dm, rx, shadeBrightHandler, changed | brightness);/' || fails=$((fails+1))
mut "BRIGHT-M10 the timer never stopped"          ChooserActivity.java  "SHADE-BRIGHTNESS"  's/(shadeBrightPolling = false;)\n\s*shadeBrightHandler\.removeCallbacks\(shadeBrightTick\);/$1/' || fails=$((fails+1))
mut "BRIGHT-M11 the close's GONE keeps listening" ChooserActivity.java  "SHADE-BRIGHTNESS"  's/gateShade\.setVisibility\(View\.GONE\); stopShadeBrightness\(\);/gateShade.setVisibility(View.GONE);/' || fails=$((fails+1))
mut "BRIGHT-M12 the listener re-reads under a finger" ChooserActivity.java "SHADE-BRIGHTNESS" 's/ \|\| gateShade\.getVisibility\(\) != View\.VISIBLE \|\| shadeTracking\) return;/) return;/' || fails=$((fails+1))
mut "SHADE-M11 Back escapes the gate"            ChooserActivity.java  "SHADE-BACK"        's/(if \(gateShade != null && gateShade\.getVisibility\(\) == View\.VISIBLE\) closeGateShade\(\);)/$1\n        else super.onBackPressed();/' || fails=$((fails+1))
mut "SHADE-M12 the handle opens without the guard" ChooserActivity.java "SHADE-OPEN"        's/hit\.setOnClickListener\(v -> openGateShade\(\)\);/hit.setOnClickListener(v -> gateShade.setVisibility(View.VISIBLE));/' || fails=$((fails+1))
mut "SHADE-M13 the buttons lose their round surface" ChooserActivity.java "SHADE-ROUND"    's/\n\s*disc\.setBackground\(round\);//' || fails=$((fails+1))
mut "SHADE-M14 the bare control back in the cell"  ChooserActivity.java "SHADE-ROUND"       's/disc\.addView\(control, new android\.widget\.FrameLayout\.LayoutParams\(dp\(44\), dp\(44\), Gravity\.CENTER\)\);/cell.addView(control, new LinearLayout.LayoutParams(dp(44), dp(44)));/' || fails=$((fails+1))
mut "SHADE-M15 the disc a square"                ChooserActivity.java  "SHADE-ROUND"       's/\n\s*round\.setShape\(GradientDrawable\.OVAL\);//' || fails=$((fails+1))
# NWP-20261225-13: the shade follows the finger.
mut "D1 dragFraction without the clamp"         GateShade.java        "C-SHADE-DRAG"      's/return Math\.max\(0f, Math\.min\(1f, travelPx \/ shadeHeightPx\)\);/return travelPx \/ shadeHeightPx;/' || fails=$((fails+1))
mut "D2 settlesOpen ignores the velocity"       GateShade.java        "C-SHADE-SETTLE fling" 's/\n\s*if \(velocityPxPerS >= flingPxPerS && openPx >= minTravelPx\) return true;\n\s*if \(velocityPxPerS <= -flingPxPerS\) return false;//' || fails=$((fails+1))
mut "D3 the half-way threshold 0.9"             GateShade.java        "C-SHADE-SETTLE slow" 's/return fraction >= 0\.5f;/return fraction >= 0.9f;/' || fails=$((fails+1))
mut "D4 the swipe opens the shade at once"      ChooserActivity.java  "SHADE-DRAG"        's/if \(GateShade\.opensOnSwipe\(downY, dy, dx, dp\(GateShade\.EDGE_DP\), slop\) && prepareGateShade\(\)\) \{/if (GateShade.opensOnSwipe(downY, dy, dx, dp(GateShade.EDGE_DP), slop)) { openGateShade();/' || fails=$((fails+1))
mut "D5 a release always settles open"          ChooserActivity.java  "SHADE-SETTLE"      's/settleGateShade\(GateShade\.releaseOpens\(gateFormLocked, GateShade[^;]*\)\);/settleGateShade(true);/' || fails=$((fails+1))
mut "D6 closeGateShade hides with no animation" ChooserActivity.java  "SHADE-ANIM"        's/(private void closeGateShade\(\) \{\n\s*)settleGateShade\(false\);/${1}if (gateShade != null) gateShade.setVisibility(View.GONE);/' || fails=$((fails+1))
# RF-001 and RF-002 (review of NWP-20261225-13): a lock between DOWN and the drag; a drag that interrupts an animation.
mut "D7 closesOnSwipe ignores the lock"         GateShade.java        "C-SHADE-LOCKDRAG"  's/\n\s*if \(!mayOpen\(formLocked\)\) return false;\n(\s*if \(-dy <= slopPx\))/\n$1/' || fails=$((fails+1))
mut "D8 the drag up starts under a locked form" ChooserActivity.java  "SHADE-DRAG"        's/GateShade\.closesOnSwipe\(dy, dx, slop, gateFormLocked\)/GateShade.closesOnSwipe(dy, dx, slop, false)/' || fails=$((fails+1))
mut "D9 releaseOpens ignores the lock"          GateShade.java        "C-SHADE-LOCKRELEASE" 's/return mayOpen\(formLocked\) && settlesOpen\(/return settlesOpen(/' || fails=$((fails+1))
mut "D10 the release reads no lock"             ChooserActivity.java  "SHADE-SETTLE"      's/settleGateShade\(GateShade\.releaseOpens\(gateFormLocked, /settleGateShade(GateShade.releaseOpens(false, /' || fails=$((fails+1))
mut "D11 dragTranslation from zero"             GateShade.java        "C-SHADE-RESUME;C-SHADE-RESUME follows" 's/Math\.min\(0f, startTy \+ dy\)/Math.min(0f, dy)/' || fails=$((fails+1))
mut "D12 the drag up starts from zero"          ChooserActivity.java  "SHADE-DRAG"        's/dragGen = holdGateShade\(\); startTy = gateShadePanel\.getTranslationY\(\);/dragGen = holdGateShade(); startTy = 0f;/' || fails=$((fails+1))
# NWP-20261206-28: the top edge band is 96 dp, and the swipe reads it from GateShade.
mut "D13 the band back to 32 dp"               GateShade.java        "C-SHADE-EDGE"      's/static final int EDGE_DP = 96;/static final int EDGE_DP = 32;/' || fails=$((fails+1))
mut "D14 the swipe's band a literal 32 dp"      ChooserActivity.java  "SHADE-DRAG"        's/dp\(GateShade\.EDGE_DP\), slop\) && prepareGateShade/dp(32), slop) \&\& prepareGateShade/' || fails=$((fails+1))
# NWP-20261206-30: SystemUI's pull at the gate.
mut "PULL-M1 pullOpens ignores the foreground"   GateShade.java        "C-SHADE-PULL"      's/return foreground && gateShown && !shadeOpen;/return gateShown \&\& !shadeOpen;/' || fails=$((fails+1))
mut "PULL-M2 the receiver acts in any user"      GateShadePullReceiver.java "SHADE-PULL"   's/\n\s*if \(android\.os\.Process\.myUserHandle\(\)\.getIdentifier\(\) != 0\) return;//' || fails=$((fails+1))
mut "PULL-M3 the old pull shows the shade by hand" ChooserActivity.java "SHADE-PULL"       's/if \(GateShade\.pullOpens\(foreground, gateShown, shadeOpen\)\) openGateShade\(\);/if (GateShade.pullOpens(foreground, gateShown, shadeOpen)) gateShade.setVisibility(View.VISIBLE);/' || fails=$((fails+1))
# NWP-20261215-04: the status-bar pull follows the finger.
mut "PULL-M4 a stale broadcast moves the shade"   GateShade.java        "C-SHADE-PULLTAKES" 's/return pull == curPull && seq > lastSeq;/return pull == curPull;/' || fails=$((fails+1))
mut "PULL-M5 another pull's broadcast taken"      GateShade.java        "C-SHADE-PULLTAKES" 's/return pull == curPull && seq > lastSeq;/return seq > lastSeq;/' || fails=$((fails+1))
mut "PULL-M6 no phase ignored"                    GateShade.java        "C-SHADE-PULLPHASE" 's/if \(raw == null\) return PULL_OPEN;/if (raw == null) return null;/' || fails=$((fails+1))
mut "PULL-M7 an unknown phase read as cancel"     GateShade.java        "C-SHADE-PULLPHASE" 's/default: return null;/default: return PULL_CANCEL;/' || fails=$((fails+1))
mut "PULL-M8 the pull ignores the stream order"   ChooserActivity.java  "SHADE-PULL"        's/\n\s*if \(!GateShade\.pullTakes\(phase, pull, seq, shadePullId, shadePullSeq\)\) return;//' || fails=$((fails+1))
mut "PULL-M9 the release always opens"            ChooserActivity.java  "SHADE-PULL"        's/settleGateShade\(GateShade\.releaseOpens\(gateFormLocked,\n(\s*)GateShade\.dragFraction\(h \+ gateShadePanel\.getTranslationY\(\), h\),\n\s*h \+ gateShadePanel\.getTranslationY\(\), vy, fling, dp\(GateShade\.FLING_MIN_TRAVEL_DP\)\)\);/settleGateShade(true);/' || fails=$((fails+1))
mut "PULL-M10 the pull starts from zero"          ChooserActivity.java  "SHADE-PULL"        's/shadePullStartTy = gateShadePanel\.getTranslationY\(\);/shadePullStartTy = 0f;/' || fails=$((fails+1))
# NWP-20270101-06: a release opens the shade by fling only at SystemUI's threshold and past the minimum travel.
mut "FLING-M1 settlesOpen ignores the travel"     GateShade.java        "C-SHADE-FLING brush" 's/if \(velocityPxPerS >= flingPxPerS && openPx >= minTravelPx\) return true;/if (velocityPxPerS >= flingPxPerS) return true;/' || fails=$((fails+1))
mut "FLING-M2 FLING_DP_PER_S back to 50"          GateShade.java        "C-SHADE-FLING const" 's/static final float FLING_DP_PER_S = 250f;/static final float FLING_DP_PER_S = 50f;/' || fails=$((fails+1))
mut "FLING-M3 the band on the platform's fling"   ChooserActivity.java  "SHADE-SETTLE"      's/float fling = GateShade\.FLING_DP_PER_S \* getContext\(\)\.getResources\(\)\.getDisplayMetrics\(\)\.density;/float fling = android.view.ViewConfiguration.get(getContext()).getScaledMinimumFlingVelocity();/' || fails=$((fails+1))
mut "FLING-M4 the pull on the platform's fling"   ChooserActivity.java  "SHADE-PULL"        's/float fling = GateShade\.FLING_DP_PER_S \* getResources\(\)\.getDisplayMetrics\(\)\.density;/float fling = android.view.ViewConfiguration.get(this).getScaledMinimumFlingVelocity();/' || fails=$((fails+1))
mut "FLING-M5 the pull passes no minimum travel"  ChooserActivity.java  "SHADE-PULL"        's/(\n\s*h \+ gateShadePanel\.getTranslationY\(\), vy, fling, )dp\(GateShade\.FLING_MIN_TRAVEL_DP\)\)\);/${1}0f));/' || fails=$((fails+1))
mut "FLING-M6 the travel test strict"             GateShade.java        "C-SHADE-FLING edge" 's/openPx >= minTravelPx\) return true;/openPx > minTravelPx) return true;/' || fails=$((fails+1))
# NWP-20261225-14: the shade's Wi-Fi and Airplane mode tiles (docs/product-decisions.md 2026-12-03).
mut "TILES-M1 the tile row after the Brightness label" ChooserActivity.java "SHADE-TILES"     's/\n\s*panel\.addView\(tiles, tilesLp\);//; s/(\n(\s*)panel\.addView\(bLabel, bLabelLp\);)/$1\n$2panel.addView(tiles, tilesLp);/' || fails=$((fails+1))
mut "TILES-M2 a tile set from the tapped value"   ChooserActivity.java  "SHADE-TILES"       's/showShadeWifi\(seen, raw\);/showShadeWifi(want, raw);/' || fails=$((fails+1))
mut "TILES-M3 setGateWifi called on the UI thread" ChooserActivity.java "SHADE-TILES"       's/(\n(\s*)new Thread\(\(\) -> \{)\n\s*final Boolean seen = setGateWifi\(want\);/\n$2final Boolean seen = setGateWifi(want);$1/' || fails=$((fails+1))
mut "TILES-M4 the arrow without closeGateShade"   ChooserActivity.java  "SHADE-TILES"       's/wifiArrow\.setOnClickListener\(v -> \{ closeGateShade\(\); setContentView/wifiArrow.setOnClickListener(v -> { setContentView/' || fails=$((fails+1))
mut "TILES-M5 wifiSub returns the name when disabled" GateShade.java    "C-SHADE-WIFISUB off" 's/\n\s*if \(!enabled\) return OFF;//' || fails=$((fails+1))
mut "TILES-M6 airplaneSub claims On on a null read" GateShade.java      "C-SHADE-AIRSUB null" 's/if \(seen != null && seen == want\) return want \? ON : OFF;/if (seen == null || seen == want) return want ? ON : OFF;/' || fails=$((fails+1))
mut "TILES-M7 the offline-session line always VISIBLE" ChooserActivity.java "SHADE-TILES"   's/shadeAirLine\.setVisibility\(Boolean\.TRUE\.equals\(seen\) \? View\.VISIBLE : View\.GONE\);/shadeAirLine.setVisibility(View.VISIBLE);/' || fails=$((fails+1))
mut "TILES-M8 setWifiEnabled outside the try"     ChooserActivity.java  "SHADE-TILES"       's/\n\s*wrote = wm\.setWifiEnabled\(want\);(\n\s*\} catch \(Throwable t\) \{\n[^\n]*\n(\s*)\})/$1\n$2wrote = wm.setWifiEnabled(want);/' || fails=$((fails+1))
mut "TILES-M9 wifiSettled ignores the 5000 ms bound" GateShade.java     "C-SHADE-WIFISETTLED" 's/ \|\| elapsedMs >= WIFI_READBACK_MS//' || fails=$((fails+1))
mut "TILES-M10 the open reads no tile"            ChooserActivity.java  "SHADE-TILES"       's/\n\s*readShadeTiles\(\);//' || fails=$((fails+1))
mut "TILES-M11 the name lands on a closed shade"  ChooserActivity.java  "SHADE-TILES"       's/(if \(gen != shadeNameGen \|\| gateShade == null) \|\| gateShade\.getVisibility\(\) != View\.VISIBLE\) return;/$1) return;/' || fails=$((fails+1))
# RF-001: the Wi-Fi tile follows the radio after airplane mode moves it.
mut "TILES-M12 the open never listens for Wi-Fi"  ChooserActivity.java  "SHADE-WIFI-FOLLOW" 's/\n\s*listenShadeWifi\(\);//' || fails=$((fails+1))
mut "TILES-M13 a Wi-Fi broadcast leaves the tile" ChooserActivity.java  "SHADE-WIFI-FOLLOW" 's/(\n\s*final Boolean wifi = GateShade\.wifiFromState\(state\);)\n\s*showShadeWifi\(wifi, null\);/$1/' || fails=$((fails+1))
mut "TILES-M14 a broadcast during the write dropped" ChooserActivity.java "SHADE-WIFI-FOLLOW" 's/if \(!shadeWifi\.hear\(state\)\) return;/if (shadeWifi.running()) return;/' || fails=$((fails+1))
mut "TILES-M15 a moving radio reads as off"       GateShade.java        "C-SHADE-WIFISTATE" 's/if \(state == WIFI_STATE_DISABLED\) return Boolean\.FALSE;/if (state == WIFI_STATE_DISABLED || state == WIFI_STATE_DISABLING) return Boolean.FALSE;/' || fails=$((fails+1))
mut "TILES-M16 the tile never reads disabled"     GateShade.java        "C-SHADE-WIFISTATE airplane" 's/\n\s*if \(state == WIFI_STATE_DISABLED\) return Boolean\.FALSE;//' || fails=$((fails+1))
mut "TILES-M18 the write's end ignores the kept broadcast" ChooserActivity.java "SHADE-WIFI-FOLLOW" 's/if \(!shadeWifi\.heardDuringWrite\(\)\) \{/if (true) {/' || fails=$((fails+1))
mut "TILES-M19 WifiWrite drops a broadcast"       GateShade.java        "C-SHADE-WIFIWRITE overlap" 's/\n\s*heard = state;//' || fails=$((fails+1))
mut "TILES-M20 WifiWrite's end returns the read back" GateShade.java    "C-SHADE-WIFIWRITE overlap" 's/return h == null \? seen : wifiFromState\(h\);/return seen;/' || fails=$((fails+1))
mut "TILES-M21 WifiWrite keeps a broadcast past its end" GateShade.java "C-SHADE-WIFIWRITE newest" 's/(Integer h = heard;\n\s*running = false;)\n\s*heard = null;/$1/' || fails=$((fails+1))
mut "TILES-M22 WifiWrite starts a second write"  GateShade.java        "C-SHADE-WIFIWRITE overlap" 's/\n\s*if \(running\) return false;\n(\s*running = true;)/\n$1/' || fails=$((fails+1))
mut "TILES-M17 the receiver never unregistered"   ChooserActivity.java  "SHADE-WIFI-FOLLOW" 's/\n\s*try \{ unregisterReceiver\(shadeWifiRx\); \} catch \(Exception ignored\) \{\}//' || fails=$((fails+1))

# The control: a comment edit must survive.
d=$(mktemp -d -p "$W") || exit 1
cp "$SRC"/*.java "$d/"
perl -0pi -e 's/(\/\/ NWP-20261211-10: the B3 chip)/$1 (control edit)/' "$d/ChooserActivity.java"
if cmp -s "$SRC/ChooserActivity.java" "$d/ChooserActivity.java"; then echo "  INERT     control -- the comment edit changed nothing"; fails=$((fails+1))
elif check_all "$d" >/dev/null 2>&1; then echo "  survived  control (a comment edit) -- as it must"
else echo "  FAILED    control -- a comment edit broke the suite"; fails=$((fails+1))
fi
rm -rf "$d"
[ "$fails" -eq 0 ] && echo "== all $total mutations convicted, the control survived" || { echo "== $fails mutation(s) or the control not right"; exit 1; }
