#!/usr/bin/env bash
# test-gate-airplane-java.sh [--mutate] -- the gate's Airplane mode control, run under javac (NWP-20261109-21; the
# shade's tile since NWP-20261225-14).
#
# WHY THIS IS COMMITTED. The gate's own airplane value is what roamd's dtclaim records when the next session first
# comes to the front and dtrelease restores at its release (docs/product-decisions.md, 2026-10-20, Q072).
# GateAirplane.java decides the bound and the words and is pure Java, so it is compiled here and run against
# GateAirplaneCases; the screen glue in ChooserActivity.java (which javac cannot compile off the build host) is pinned
# by anchor. NWP-20261225-14 (docs/product-decisions.md 2026-12-03, "the gate shade adds a Wi-Fi tile and an Airplane
# mode tile; Airplane mode leaves gate Settings ...") moved the control from gate Settings to the shade's tile, so the
# pins are: buildSettingsScreen names no GateAirplane; the tile once in buildGateShade, with the offline-session line;
# the single setAirplaneMode write inside a try, reached only from the tile's named Thread (setGateAirplane( twice:
# the declaration and that call); the bounded re-read; the tile, its fill and the line set from the READ value; the
# verdict on the tile's own subtitle (never swMsg or a Toast); every open reads airplane_mode_on again; and no
# settings-key write of airplane_mode_on anywhere in the chooser.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK.
#
#   bash test-gate-airplane-java.sh            # the cases and the pins
#   bash test-gate-airplane-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
GA="$SRC/GateAirplane.java"
CA="$SRC/ChooserActivity.java"
CASES="$root/core/chooser/tests/gate-airplane/GateAirplaneCases.java"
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
command -v perl >/dev/null 2>&1 || { echo "FAIL: this suite needs perl" >&2; exit 2; }
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }
TIMEOUT=""
command -v timeout >/dev/null 2>&1 && TIMEOUT="timeout 60"

# body <file> <signature-regex>: the method from its signature line to the line "    }" closing it.
body() {
  RE="$2" awk '$0 ~ ENVIRON["RE"] { on = 1 } on { print } on && /^    }$/ { exit }' "$1"
}

# count <text> <fixed-string>: how many lines of text contain the string.
count() {
  local c
  c=$(printf '%s\n' "$1" | grep -cF -e "$2" || true)
  echo "$c"
}

# line <text> <fixed-string>: the first line number of text holding the string, 0 when none.
line() {
  local n
  n=$(printf '%s\n' "$1" | grep -nF -e "$2" | head -1 | cut -d: -f1)
  echo "${n:-0}"
}

# suite <GateAirplane.java> <ChooserActivity.java>: 0 pass, 1 a case or a pin failed, 2 extraction, 3 compile.
suite() {
  local ga="$1" ca="$2" d settings setter shade tap show readt thread rest n f
  [ -f "$ga" ] || { echo "  PIN   GateAirplane.java does not exist" >&2; return 1; }
  [ -f "$ca" ] || { echo "  PIN   ChooserActivity.java does not exist" >&2; return 1; }
  settings=$(body "$ca" 'private View buildSettingsScreen\(\)')
  setter=$(body "$ca" 'private Boolean setGateAirplane\(boolean want\)')
  shade=$(body "$ca" 'private View buildGateShade\(')
  tap=$(body "$ca" 'private void tapShadeAirplane\(\)')
  show=$(body "$ca" 'private void showShadeAirplane\(boolean want, Boolean seen\)')
  readt=$(body "$ca" 'private void readShadeTiles\(\)')
  [ -n "$settings" ] || { echo "  PIN   buildSettingsScreen not found" >&2; return 2; }
  [ -n "$shade" ] || { echo "  PIN   buildGateShade not found" >&2; return 2; }

  # P1 (NWP-20261225-14): the Airplane mode control is the shade's tile, once, and gate Settings holds no GateAirplane
  # reference (docs/product-decisions.md 2026-12-03: "Airplane mode leaves gate Settings").
  n=$(printf '%s\n' "$settings" | grep -vE '^[[:space:]]*(//|\*|/\*)' | grep -cF 'GateAirplane' || true)
  [ "$n" = 0 ] || { echo "  PIN   buildSettingsScreen's code names GateAirplane on $n line(s), want 0" >&2; return 1; }
  n=$(count "$shade" 'shadeAirTile = shadeTile(GateAirplane.ROW, shadeAirSub);')
  [ "$n" = 1 ] || { echo "  PIN   buildGateShade has the Airplane mode tile $n times, not once" >&2; return 1; }
  n=$(grep -cF 'shadeTile(GateAirplane.ROW' "$ca" || true)
  [ "$n" = 1 ] || { echo "  PIN   ChooserActivity has the Airplane mode tile $n times, not once" >&2; return 1; }
  n=$(grep -cF 'setText(GateAirplane.ROW)' "$ca" || true)
  [ "$n" = 0 ] || { echo "  PIN   ChooserActivity still sets a control's text to GateAirplane.ROW ($n)" >&2; return 1; }
  case "$shade" in *"shadeAirLine.setText(GateAirplane.SUB);"*) ;; *) echo "  PIN   the shade has no offline-session line" >&2; return 1 ;; esac
  case "$shade" in *"shadeAirTile.setOnClickListener(v -> tapShadeAirplane());"*) ;; *) echo "  PIN   the tile's tap does not run tapShadeAirplane" >&2; return 1 ;; esac

  # P2: the one write, in a try, followed by a re-read bounded by settled().
  [ -n "$setter" ] || { echo "  PIN   setGateAirplane not found" >&2; return 1; }
  n=$(grep -c 'setAirplaneMode(' "$ca" || true)
  [ "$n" = 1 ] || { echo "  PIN   setAirplaneMode appears $n times in ChooserActivity, not once" >&2; return 1; }
  printf '%s\n' "$setter" | perl -0ne 'exit(/try \{[^}]*getSystemService\(android\.net\.ConnectivityManager\.class\)\.setAirplaneMode\(want\);/s ? 0 : 1)' \
    || { echo "  PIN   setGateAirplane does not call ConnectivityManager.setAirplaneMode inside a try" >&2; return 1; }
  printf '%s\n' "$setter" | perl -0ne 'exit(/while \(true\) \{.*?AIRPLANE_MODE_ON.*?GateAirplane\.settled\(want, seen, [^\n]*break;\s*[^\n]*sleep\(GateAirplane\.STEP_MS\)/s ? 0 : 1)' \
    || { echo "  PIN   the re-read loop is not bounded by GateAirplane.settled" >&2; return 1; }

  # P3: the helper is reached only from inside the tile's named Thread: its declaration and that one call.
  [ -n "$tap" ] || { echo "  PIN   tapShadeAirplane not found" >&2; return 1; }
  thread=$(printf '%s\n' "$tap" | awk '/new Thread\(\(\) -> \{/ { on = 1 } on { print } on && /"nowhere-gate-airplane"\)\.start\(\);/ { exit }')
  case "$thread" in *"final Boolean seen = setGateAirplane(want);"*) ;; *) echo "  PIN   setGateAirplane is not called inside the named Thread" >&2; return 1 ;; esac
  rest=$(printf '%s\n' "$tap" | awk '/new Thread\(\(\) -> \{/ { skip = 1 } !skip { print } skip && /"nowhere-gate-airplane"\)\.start\(\);/ { skip = 0 }')
  case "$rest" in *"setGateAirplane("*) echo "  PIN   setGateAirplane is called outside the Thread" >&2; return 1 ;; esac
  n=$(grep -c 'setGateAirplane(' "$ca" || true)
  [ "$n" = 2 ] || { echo "  PIN   setGateAirplane( appears $n times, not its declaration and the one call" >&2; return 1; }
  case "$tap" in *"final boolean want = !shadeAirOn;"*) ;; *) echo "  PIN   the tap does not want the opposite of the last read" >&2; return 1 ;; esac

  # P4: the tile, its fill and the offline-session line are set from the READ value.
  case "$thread" in *"showShadeAirplane(want, seen);"*) ;; *) echo "  PIN   the thread does not show the read value" >&2; return 1 ;; esac
  [ -n "$show" ] || { echo "  PIN   showShadeAirplane not found" >&2; return 1; }
  for f in 'shadeAirOn = seen;' 'shadeAirTile.setEnabled(seen != null);' 'paintShadeTile(shadeAirTile, seen);' \
      'shadeAirLine.setVisibility(Boolean.TRUE.equals(seen) ? View.VISIBLE : View.GONE);'; do
    case "$show" in *"$f"*) ;; *) echo "  PIN   showShadeAirplane does not hold <$f>" >&2; return 1 ;; esac
  done
  n=$(printf '%s\n' "$tap" "$show" | grep -cE 'paintShadeTile\([^,]*, want|shadeAirOn = want|setChecked\(want|equals\(want\)' || true)
  [ "$n" = 0 ] || { echo "  PIN   the tile is set from the tapped value" >&2; return 1; }

  # P5: the verdict is the tile's own subtitle (GateShade.airplaneSub), never another line or a Toast.
  case "$show" in *"shadeAirSub.setText(GateShade.airplaneSub(want, seen));"*) ;; *) echo "  PIN   the verdict is not the tile's subtitle" >&2; return 1 ;; esac
  case "$tap$show" in *swMsg*|*settingVerdict*|*"Toast."*) echo "  PIN   the tile references swMsg, settingVerdict or a Toast" >&2; return 1 ;; esac

  # P6: every open reads airplane_mode_on again and sets the tile from it.
  case "$(body "$ca" 'private boolean prepareGateShade\(\)')" in *"readShadeTiles();"*) ;; *) echo "  PIN   prepareGateShade does not read the tiles" >&2; return 1 ;; esac
  case "$readt" in *"android.provider.Settings.Global.AIRPLANE_MODE_ON, 0) == 1;"*) ;; *) echo "  PIN   the tile's state is not read from airplane_mode_on" >&2; return 1 ;; esac
  case "$readt" in *"showShadeAirplane(air != null && air, air);"*) ;; *) echo "  PIN   the open does not show the read airplane value" >&2; return 1 ;; esac

  # P7: no settings-key write of airplane_mode_on in any chooser source (the given ChooserActivity included).
  for f in "$ca" $(find "$root/core/chooser/src" -name '*.java' ! -name ChooserActivity.java); do
    perl -0ne 'exit(/Settings\.(Global|System)\.put\w*\([^;]*(AIRPLANE_MODE_ON|airplane_mode_on)|settings put global airplane_mode_on/s ? 1 : 0)' "$f" \
      || { echo "  PIN   $f writes the airplane_mode_on settings key" >&2; return 1; }
  done

  d=$(mktemp -d -p "$W") || return 2
  mkdir -p "$d/com/nowhere/chooser"
  cp "$ga" "$d/com/nowhere/chooser/GateAirplane.java"
  sed -e '1i package com.nowhere.chooser;' "$CASES" > "$d/com/nowhere/chooser/GateAirplaneCases.java"
  if ! "$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$W" -d "$d/out" \
      "$d/com/nowhere/chooser/GateAirplane.java" "$d/com/nowhere/chooser/GateAirplaneCases.java" > "$d/javac.out" 2>&1; then
    sed 's/^/    /' "$d/javac.out" >&2; rm -rf "$d"; return 3
  fi
  if ! $TIMEOUT "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/out" com.nowhere.chooser.GateAirplaneCases > "$d/run.out" 2>&1; then
    grep -v '^ok' "$d/run.out" >&2 || true
    rm -rf "$d"; return 1
  fi
  [ "$MUTATE" = yes ] || sed 's/^/  /' "$d/run.out"
  rm -rf "$d"
  return 0
}

echo "== $GA"
suite "$GA" "$CA"; rc=$?
[ "$rc" = 0 ] || { echo "FAILED (exit $rc)"; exit 1; }
echo "== pass"
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED -- a mutant that does not apply or compile proves nothing)"
# mut <label> <which: ga|ca> <perl-expr>
mut() {
  local d gaf caf src m rc
  d=$(mktemp -d -p "$W") || return 1
  gaf="$GA"; caf="$CA"
  case "$2" in
    ga) src="$GA"; gaf="$d/GateAirplane.java" ;;
    ca) src="$CA"; caf="$d/ChooserActivity.java" ;;
  esac
  m="$d/$(basename "$src")"
  if ! perl -0pe "$3" "$src" > "$m"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if [ ! -s "$m" ]; then echo "  ERROR     $1 -- the mutant is empty"; rm -rf "$d"; return 1; fi
  if cmp -s "$src" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  suite "$gaf" "$caf" > "$d/out" 2>&1; rc=$?
  case "$rc" in
    1) echo "  convicted $1" ;;
    0) echo "  SURVIVED  $1"; rm -rf "$d"; return 1 ;;
    *) echo "  BROKEN    $1 -- exit $rc, not a conviction"; sed 's/^/      /' "$d/out"; rm -rf "$d"; return 1 ;;
  esac
  rm -rf "$d"
}

fails=0
mut "M1 settled ignores the time bound" ga 's/ \|\| elapsedMs >= READBACK_MS//' || fails=$((fails+1))
mut "M2 the toast confirms without the read-back" ga 's/if \(seen != null && seen == want\) return want/if (true) return want/' || fails=$((fails+1))
mut "M3 the tile's fill from the tapped value" ca 's/paintShadeTile\(shadeAirTile, seen\);/paintShadeTile(shadeAirTile, want);/' || fails=$((fails+1))
mut "M4 the write moved onto the UI thread" ca 's/new Thread\(\(\) -> \{\n(\s*)final Boolean seen = setGateAirplane\(want\);/final Boolean seen = setGateAirplane(want);\n$1new Thread(() -> {/' || fails=$((fails+1))
mut "M5 the apSw block restored in gate Settings" ca 's/(\n        \/\/ Messages & calls \(#146\))/\n        final android.widget.Switch apSw = GateSwitch.style(new android.widget.Switch(this), GatePalette.active());\n        apSw.setText(GateAirplane.ROW);\n        connCard.addView(apSw, new LinearLayout.LayoutParams(MATCH, WRAP));\n$1/' || fails=$((fails+1))
mut "M6 a Settings.Global.putInt write added" ca 's/(\n(\s*)final Boolean seen = setGateAirplane\(want\);)/\n$2android.provider.Settings.Global.putInt(getContentResolver(),\n$2        android.provider.Settings.Global.AIRPLANE_MODE_ON, want ? 1 : 0);$1/' || fails=$((fails+1))
mut "M7 the verdict written to swMsg, not the tile" ca 's/shadeAirSub\.setText\(GateShade\.airplaneSub/swMsg.setText(GateShade.airplaneSub/' || fails=$((fails+1))
mut "M8 the offline-session line always VISIBLE" ca 's/shadeAirLine\.setVisibility\(Boolean\.TRUE\.equals\(seen\) \? View\.VISIBLE : View\.GONE\);/shadeAirLine.setVisibility(View.VISIBLE);/' || fails=$((fails+1))
mut "M9 a second setGateAirplane caller" ca 's/(\n(\s*)shadeAirTile\.setOnClickListener\(v -> tapShadeAirplane\(\)\);)/$1\n$2new Thread(() -> setGateAirplane(false), "nowhere-gate-airplane-off").start();/' || fails=$((fails+1))
[ "$fails" = 0 ] || { echo "FAILED: $fails mutant(s) not convicted"; exit 1; }
echo "== all 9 mutations convicted"
