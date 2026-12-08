#!/usr/bin/env bash
# test-napps-look-java.sh [--mutate] -- nApps and the two in-session chooser dialogs draw in the gate's light/dark
# look, under javac (NWP-20261117-31); nApps is direction M of the approved mockup (NWP-20261209-06).
#
# WHY THIS IS COMMITTED. docs/product-decisions.md (2026-10-29, "Profile and nApps follow the gate's light/dark look")
# puts nApps in the gate's one device-wide look; its inference puts MaterializingActivity and PlayFetchAskActivity
# there too. ChooserActivity.mirrorGateLook() copies the owner's choice into the Global setting
# GatePalette.GLOBAL_KEY (NWP-20261117-21). The two dialogs read it through GatePalette.forLook. nApps depends on the
# chooser for DATA ONLY (no classpath, no resource, no socket, no INTERNET), so NappsLook restates the key and holds
# its own two palettes; a Settings.Global read is data. The 2026-11-17 entry ("nApps gets the mixed look (M) ...")
# rebuilds nApps as M: the gate's teal as the dark accent, badges, a meter, an app page that points to Your apps, and
# an add's progress inside nApps with the notification's figures.
#
# The CASES compile NappsLook, NappsBadges, NappsMeter, NappsProgress and NappsAction as-is with
# core/napps/tests/napps-look/NappsLookCases.java (the key, light() only for exactly "light", M's values, each LIGHT
# text role 4.5:1 on every LIGHT fill, onAccent 4.5:1 on accent in both looks) and NappsHelperCases.java (each notice
# its own badge with the old words, the meter amber only past 80% on the chooser's own storage line, the progress text
# equal to the chooser's InstallProgress.text, "Pinned" only with a cert). The chooser side is compiled with them: its
# own InstallProgress.java, and ProfileActivity.formatHeadroom + humanBytes lifted verbatim into a class ChooserSide.
# The PINS check what the cases cannot see: NappsLook.GLOBAL_KEY equals GatePalette.GLOBAL_KEY; StoreActivity and
# AppDetailActivity read the key before super.onCreate and take the light theme only in light mode; StoreActivity
# applies the look before its first view; no nApps source but NappsLook holds a colour literal; no LocalSocket and no
# INTERNET permission; the manifest declares AppDetailActivity exported="false"; the page's two links send
# "your-apps" and "help-your-apps" (equal to LandingLine's) to ProfileActivity; M's words appear verbatim;
# MaterializingActivity and PlayFetchAskActivity read GatePalette.GLOBAL_KEY before super.onCreate; MaterializingActivity
# takes the light dialog theme only in light mode, and PlayFetchAskActivity sets no theme and calls GatePalette.use(look)
# before it draws its design A sheet (NWP-20261217-26); MaterializingActivity's spinner takes look.accent, not
# StatusLine.BUSY.
#
# Exit codes: 0 pass, 1 a case or a pin failed (or a mutant survived), 2 a source is missing or no javac. A cases
# compile failure does not stop the pins: they still run, and the suite then fails.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-napps-look-java.sh            # the cases and the pins
#   bash test-napps-look-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
CSRC="$root/core/chooser/src/com/nowhere/chooser"
NSRC="$root/core/napps/src/com/nowhere/napps"
MAN="$root/core/napps/AndroidManifest.xml"
TDIR="$root/core/napps/tests/napps-look"
CASES="$TDIR/NappsLookCases.java"
HCASES="$TDIR/NappsHelperCases.java"
# The chooser files the suite reads.
CFILES="MaterializingActivity.java PlayFetchAskActivity.java GatePalette.java InstallProgress.java ProfileActivity.java LandingLine.java"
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

# line_of <text> <fixed-string> -> "<count> <first line number>" of the lines holding the string (the string goes
# through the environment: awk -v would turn its \n into a newline)
line_of() {
  printf '%s\n' "$1" | S="$2" awk 'index($0, ENVIRON["S"]) { n++; if (!first) first=NR } END { print n+0, first+0 }'
}

# one <text> <fixed-string> <pin> -> the line number of the one line holding the string, or a failure (rc 1)
one() {
  local n l
  read -r n l <<<"$(line_of "$1" "$2")"
  [ "$n" = 1 ] || { echo "--- FAIL $3: $n lines hold: $2 -- want 1" >&2; return 1; }
  echo "$l"
}

# none_re <text> <ERE> <pin> -> rc 1 when any line matches the pattern
none_re() {
  local hits
  hits=$(printf '%s\n' "$1" | grep -nE "$2" || true)
  [ -z "$hits" ] || { echo "--- FAIL $3: $(printf "%s\n" "$hits" | wc -l) lines match $2:" >&2; printf '%s\n' "$hits" | head -5 | sed 's/^/      /' >&2; return 1; }
}

# key_of <file> -> the literal of the one `static final String GLOBAL_KEY = "...";` line, or empty
key_of() {
  local hits n
  hits=$(nocomment "$(cat "$1")" | sed -nE 's/^[[:space:]]*static final String GLOBAL_KEY = "([^"]*)";[[:space:]]*$/\1/p')
  n=$(printf '%s' "$hits" | grep -c '^' || true)
  [ "$n" = 1 ] && printf '%s' "$hits"
}

FORBIDDEN='0[xX][0-9A-Fa-f]{8}|parseColor\(|Color\.(BLACK|WHITE|GRAY|DKGRAY|LTGRAY|RED|GREEN|BLUE|YELLOW|CYAN|MAGENTA)\b'
SFIELDS='BG:bg INK:ink MUTED:muted ACCENT:accent WARN:warn SURFACE:surface SURFACE2:surface2 LINE:line ON_ACCENT:onAccent'
SREAD='NappsLook.light(android.provider.Settings.Global.getString(getContentResolver(), NappsLook.GLOBAL_KEY))'
STHEME='        if (light) setTheme(android.R.style.Theme_Material_Light_NoActionBar);'
GREAD='GatePalette.forLook(android.provider.Settings.Global.getString(getContentResolver(), GatePalette.GLOBAL_KEY))'
GTHEME='        if (look == GatePalette.LIGHT) setTheme(android.R.style.Theme_Material_Light_Dialog_NoActionBar);'

# chooser_side <tree> -> writes <tree>/chooser/ChooserSide.java: the chooser's InstallProgress.text, and
# ProfileActivity.formatHeadroom + humanBytes lifted verbatim, behind two public calls the cases use. rc 1 when a
# member is not found.
chooser_side() {
  local t="$1" fh hb
  fh=$(body "$t/chooser/ProfileActivity.java" 'static CharSequence formatHeadroom(String e, boolean withManage) {')
  hb=$(body "$t/chooser/ProfileActivity.java" 'private static String humanBytes(long b) {')
  [ -n "$fh" ] && [ -n "$hb" ] || { echo "  ChooserSide: formatHeadroom or humanBytes not found in ProfileActivity" >&2; return 1; }
  {
    echo 'package com.nowhere.chooser;'
    echo 'public final class ChooserSide {'
    echo '    public static String text(long got, long total) { return InstallProgress.text(got, total); }'
    echo '    public static String headroom(String e) { CharSequence c = formatHeadroom(e, false); return c == null ? null : c.toString(); }'
    printf '%s\n%s\n' "$fh" "$hb"
    echo '}'
  } > "$t/chooser/ChooserSide.java"
}

# cases <tree> -> 0 pass, 1 a case failed, 3 a class or the cases did not compile
cases() {
  local t="$1" d rc=0
  d=$(mktemp -d -p "$W")
  chooser_side "$t" || return 3
  "$JAVAC" -encoding UTF-8 -nowarn -J-Djava.io.tmpdir="$W" -d "$d" \
    "$t/napps/NappsLook.java" "$t/napps/NappsBadges.java" "$t/napps/NappsMeter.java" "$t/napps/NappsProgress.java" \
    "$t/napps/NappsAction.java" "$t/chooser/InstallProgress.java" "$t/chooser/ChooserSide.java" \
    "$CASES" "$HCASES" >&2 || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d" com.nowhere.napps.NappsLookCases >&2 || rc=1
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d" com.nowhere.napps.NappsHelperCases >&2 || rc=1
  return "$rc"
}

# const_of <file> <NAME> -> the literal of the one `static final String NAME = "...";` line, or empty
const_of() {
  local hits n
  hits=$(nocomment "$(cat "$1")" | sed -nE 's/^[[:space:]]*static final String '"$2"' = "([^"]*)";[[:space:]]*$/\1/p')
  n=$(printf '%s' "$hits" | grep -c '^' || true)
  [ "$n" = 1 ] && printf '%s' "$hits"
}

# read_before <file> <read> <theme line> <pin> -> rc 1 unless onCreate(Bundle b) holds the read and the one setTheme
# line, both before the one super.onCreate(b); echoes the super.onCreate line number on success
read_before() {
  local f="$1" rd="$2" th="$3" pin="$4" b lsuper lread n l ltheme bad=0
  b=$(nocomment "$(body "$f" 'protected void onCreate(Bundle b) {')")
  [ -n "$b" ] || { echo "--- FAIL ${pin}: no onCreate(Bundle b) in $f" >&2; return 1; }
  lsuper=$(one "$b" 'super.onCreate(b);' "$pin") || return 1
  if lread=$(one "$b" "$rd" "$pin"); then
    [ "$lread" -lt "$lsuper" ] || {
      echo "--- FAIL ${pin}: the look is read at $lread, not before super.onCreate at $lsuper" >&2; bad=1; }
  else bad=1
  fi
  n=$(printf '%s\n' "$b" | grep -c 'setTheme(' || true)
  if [ "$n" != 1 ]; then echo "--- FAIL ${pin} theme: $n setTheme( lines in onCreate, want 1" >&2; bad=1
  else
    l=$(printf '%s\n' "$b" | grep 'setTheme(' || true)
    ltheme=$(line_of "$b" 'setTheme('); ltheme=${ltheme#* }
    [ "$l" = "$th" ] || { echo "--- FAIL ${pin} theme: the setTheme line is not under the light test: '$l'" >&2; bad=1; }
    [ "$ltheme" -lt "$lsuper" ] || {
      echo "--- FAIL ${pin} theme: setTheme at $ltheme is not before super.onCreate at $lsuper" >&2; bad=1; }
  fi
  [ "$bad" = 0 ] || return 1
  echo "$lsuper"
}

# use_before <file> <pin> -> the look read through forLook before super.onCreate, then GatePalette.use(look) after it
# and before the one SheetDialog.confirmHeld( (the sheet draws in GatePalette.active()), and no setTheme( in onCreate
# (NWP-20261217-26: the question is a design A sheet over a translucent activity, so no dialog theme is set).
use_before() {
  local f="$1" pin="$2" b lsuper lread luse lsheet n bad=0
  b=$(nocomment "$(body "$f" 'protected void onCreate(Bundle b) {')")
  [ -n "$b" ] || { echo "--- FAIL ${pin}: no onCreate(Bundle b) in $f" >&2; return 1; }
  lsuper=$(one "$b" 'super.onCreate(b);' "$pin") || return 1
  lread=$(one "$b" "$GREAD" "$pin") || bad=1
  luse=$(one "$b" 'GatePalette.use(look);' "$pin use") || bad=1
  lsheet=$(one "$b" 'SheetDialog.confirmHeld(' "$pin sheet") || bad=1
  if [ "$bad" = 0 ]; then
    [ "$lread" -lt "$lsuper" ] || { echo "--- FAIL ${pin}: the look is read at $lread, not before super.onCreate at $lsuper" >&2; bad=1; }
    [ "$lsuper" -lt "$luse" ] && [ "$luse" -lt "$lsheet" ] || {
      echo "--- FAIL ${pin} use: GatePalette.use(look); at $luse is not after super.onCreate ($lsuper) and before the sheet ($lsheet)" >&2; bad=1; }
  fi
  n=$(printf '%s\n' "$b" | grep -c 'setTheme(' || true)
  [ "$n" = 0 ] || { echo "--- FAIL ${pin} theme: $n setTheme( lines in onCreate, want 0 (the sheet takes the look)" >&2; bad=1; }
  [ "$bad" = 0 ] || return 1
  echo "$lsuper"
}

# tree <dir> -> a copy of every source the suite reads: <dir>/napps (every nApps .java and the manifest) and
# <dir>/chooser (CFILES)
tree() {
  local t="$1" f
  mkdir -p "$t/napps" "$t/chooser"
  cp "$NSRC"/*.java "$t/napps/" && cp "$MAN" "$t/napps/AndroidManifest.xml" || return 2
  for f in $CFILES; do cp "$CSRC/$f" "$t/chooser/$f" || return 2; done
}

# suite <tree> -> 0 pass, 1 a case or a pin failed, 2 a source is missing, 3 a class or the cases did not compile
# (the pins still ran). Only 1 convicts a mutant.
suite() {
  local t="$1" rc x b n pair fld role nocompile=no fails=0 f all
  local nl="$t/napps/NappsLook.java" sa="$t/napps/StoreActivity.java" ad="$t/napps/AppDetailActivity.java"
  local man="$t/napps/AndroidManifest.xml" ma="$t/chooser/MaterializingActivity.java"
  local pf="$t/chooser/PlayFetchAskActivity.java" gp="$t/chooser/GatePalette.java" ll="$t/chooser/LandingLine.java"
  local nb="$t/napps/NappsBadges.java" np="$t/napps/NappsProgress.java"
  local kn kg lsuper lapply lui lret lbar
  for x in "$nl" "$sa" "$ad" "$man" "$ma" "$pf" "$gp" "$ll" "$nb" "$np" "$CASES" "$HCASES"; do
    [ -f "$x" ] || { echo "  missing $x" >&2; return 2; }
  done
  cases "$t"; rc=$?
  case "$rc" in
    0) ;;
    1) fails=1 ;;
    3) echo "  a class or the cases did not compile; the pins still run" >&2; nocompile=yes ;;
    *) return 2 ;;
  esac

  # N1 nApps restates the key; it must be GatePalette's, byte for byte (both literals read from source).
  kn=$(key_of "$nl"); kg=$(key_of "$gp")
  if [ -z "$kn" ] || [ -z "$kg" ]; then
    echo "--- FAIL N1: no single GLOBAL_KEY literal (NappsLook: '$kn', GatePalette: '$kg')" >&2; fails=1
  elif [ "$kn" != "$kg" ]; then
    echo "--- FAIL N1: NappsLook.GLOBAL_KEY '$kn' is not GatePalette.GLOBAL_KEY '$kg'" >&2; fails=1
  fi

  # S1 no nApps source but NappsLook draws a colour from a literal: every colour comes from NappsLook.
  for f in "$t"/napps/*.java; do
    [ "$(basename "$f")" = NappsLook.java ] && continue
    none_re "$(nocomment "$(cat "$f")")" "$FORBIDDEN" "S1 a colour literal in $(basename "$f")" || fails=1
  done

  # S2/S3 onCreate reads the key through NappsLook.light and takes the light theme only in light mode, both before
  # super.onCreate.
  lsuper=$(read_before "$sa" "$SREAD" "$STHEME" 'S2') || { lsuper=0; fails=1; }

  # S4 applyLook(light) after super.onCreate and before the first view.
  b=$(nocomment "$(body "$sa" 'protected void onCreate(Bundle b) {')")
  if [ -n "$b" ] && lapply=$(one "$b" '        applyLook(light);' S4) \
     && lui=$(one "$b" '        setContentView(buildUi());' S4); then
    [ "$lsuper" -gt 0 ] && [ "$lapply" -gt "$lsuper" ] && [ "$lapply" -lt "$lui" ] || {
      echo "--- FAIL S4: order: super.onCreate at $lsuper, applyLook at $lapply, setContentView at $lui" >&2; fails=1; }
  else fails=1
  fi

  # S5 applyLook sets every field from the chosen set; dark returns before the bars; lightBars paints both bars in
  # the bg and sets both light-bar flags.
  b=$(nocomment "$(body "$sa" 'private void applyLook(boolean light) {')")
  if [ -z "$b" ]; then
    echo "--- FAIL S5: no applyLook(boolean light) in $sa" >&2; fails=1
  else
    one "$b" 'NappsLook p = light ? NappsLook.LIGHT : NappsLook.DARK;' S5 >/dev/null || fails=1
    for pair in $SFIELDS; do
      fld=${pair%%:*}; role=${pair#*:}
      n=$(printf '%s\n' "$b" | grep -cE "^[[:space:]]*${fld}[[:space:]]*= p\.${role};[[:space:]]*\$" || true)
      [ "$n" = 1 ] || { echo "--- FAIL S5: $n lines set $fld = p.$role in applyLook, want 1" >&2; fails=1; }
    done
    if lret=$(one "$b" 'if (!light) return;' S5) && lbar=$(one "$b" 'lightBars(getWindow(), p);' S5); then
      [ "$lret" -lt "$lbar" ] || { echo "--- FAIL S5: the dark return at $lret is not before the bars at $lbar" >&2; fails=1; }
    else fails=1
    fi
  fi
  b=$(nocomment "$(body "$sa" 'static void lightBars(android.view.Window w, NappsLook p) {')")
  if [ -z "$b" ]; then
    echo "--- FAIL S5: no lightBars(Window, NappsLook) in $sa" >&2; fails=1
  else
    for x in 'setStatusBarColor(p.bg)' 'setNavigationBarColor(p.bg)' 'APPEARANCE_LIGHT_STATUS_BARS' 'APPEARANCE_LIGHT_NAVIGATION_BARS'; do
      one "$b" "$x" S5 >/dev/null || fails=1
    done
  fi

  # S6 the colour fields are not final, and start from the dark set.
  for pair in $SFIELDS; do
    fld=${pair%%:*}; role=${pair#*:}
    n=$(grep -cE "^    static int ${fld}[[:space:]]+= NappsLook\.DARK\.${role};\$" "$sa" || true)
    [ "$n" = 1 ] || { echo "--- FAIL S6: $n declarations of $fld from NappsLook.DARK.$role, want 1" >&2; fails=1; }
  done
  n=$(grep -cE 'static final int (BG|INK|MUTED|ACCENT|WARN|SURFACE|SURFACE2|LINE|ON_ACCENT)\b' "$sa" || true)
  [ "$n" = 0 ] || { echo "--- FAIL S6: $n colour fields are still final" >&2; fails=1; }

  # S7 the data-only split holds: no socket in nApps, no INTERNET permission in the nApps manifest.
  all=$(for f in "$t"/napps/*.java; do nocomment "$(cat "$f")"; done)
  none_re "$all" 'LocalSocket' 'S7 a LocalSocket in nApps' || fails=1
  none_re "$(cat "$man")" 'uses-permission[^>]*android\.permission\.INTERNET' 'S7 INTERNET in the nApps manifest' \
    || fails=1

  # D1 AppDetailActivity reads the look as StoreActivity does: the key through NappsLook.light, the light theme only
  # in light mode, both before super.onCreate.
  read_before "$ad" "$SREAD" "$STHEME" 'D1' >/dev/null || fails=1

  # D2 the manifest declares AppDetailActivity once, exported="false".
  n=$(perl -0ne 'my $n = () = /<activity\s+android:name="\.AppDetailActivity"/g; print $n' "$man")
  [ "$n" = 1 ] || { echo "--- FAIL D2: $n AppDetailActivity declarations in the nApps manifest, want 1" >&2; fails=1; }
  perl -0ne 'exit(/<activity\s+android:name="\.AppDetailActivity"[^>]*?android:exported="false"/s ? 0 : 1)' "$man" || {
    echo "--- FAIL D2: AppDetailActivity is not declared android:exported=\"false\"" >&2; fails=1; }

  # D3 the two links: "Your apps ›" sends OPEN_YOUR_APPS, "Learn more" sends OPEN_HELP_YOUR_APPS, both as EXTRA_OPEN
  # to com.nowhere.chooser/.ProfileActivity; the three literals equal LandingLine's.
  for x in EXTRA_OPEN OPEN_YOUR_APPS OPEN_HELP_YOUR_APPS; do
    kn=$(const_of "$ad" "$x"); kg=$(const_of "$ll" "$x")
    if [ -z "$kn" ] || [ "$kn" != "$kg" ]; then
      echo "--- FAIL D3: AppDetailActivity.$x '$kn' is not LandingLine.$x '$kg'" >&2; fails=1
    fi
  done
  b=$(nocomment "$(cat "$ad")")
  printf '%s' "$b" | perl -0ne 'exit(/TextView yourApps = text\("Your apps ›", [^;]*;.*?yourApps\.setOnClickListener\(v -> openProfile\(OPEN_YOUR_APPS\)\);/s ? 0 : 1)' || {
    echo "--- FAIL D3: \"Your apps ›\" does not open Profile with OPEN_YOUR_APPS" >&2; fails=1; }
  printf '%s' "$b" | perl -0ne 'exit(/TextView more = text\("Learn more", [^;]*;.*?more\.setOnClickListener\(v -> openProfile\(OPEN_HELP_YOUR_APPS\)\);/s ? 0 : 1)' || {
    echo "--- FAIL D3: \"Learn more\" does not open Profile with OPEN_HELP_YOUR_APPS" >&2; fails=1; }
  [ "$(printf '%s\n' "$b" | grep -c 'openProfile(OPEN_')" = 2 ] || {
    echo "--- FAIL D3: openProfile is called other than twice" >&2; fails=1; }
  b=$(nocomment "$(body "$ad" 'private void openProfile(String open) {')")
  printf '%s' "$b" | perl -0ne 'exit(/new ComponentName\("com\.nowhere\.chooser", "com\.nowhere\.chooser\.ProfileActivity"\)\)\s*\.putExtra\(EXTRA_OPEN, open\)\);/s ? 0 : 1)' || {
    echo "--- FAIL D3: openProfile does not start com.nowhere.chooser/.ProfileActivity with EXTRA_OPEN" >&2; fails=1; }

  # D4 M's words, verbatim, where they are drawn.
  while IFS='|' read -r f x; do
    [ -n "$f" ] || continue
    n=$(nocomment "$(cat "$t/napps/$f")" | grep -cF -- "$x" || true)
    [ "$n" -ge 1 ] || { echo "--- FAIL D4: $f does not hold: $x" >&2; fails=1; }
  done <<'WORDS'
AppDetailActivity.java|text("Your apps sets whether " + label + " comes back after you sign out.", p.ink, 14)
AppDetailActivity.java|text("Your apps ›", p.accent, 14)
AppDetailActivity.java|text("Learn more", p.accent, 14)
AppDetailActivity.java|new NappsBadges.Badge(NappsBadges.CURATED, NappsBadges.Kind.ACCENT)
AppDetailActivity.java|text(NappsProgress.adding(label), p.ink, 14)
AppDetailActivity.java|text(NappsProgress.LEAVE, p.muted, 12)
AppDetailActivity.java|StoreActivity.styleAction(this, look, action, st, true);
StoreActivity.java|search.setHint("Search apps");
StoreActivity.java|tabCurated = tab("Curated");
StoreActivity.java|tabAll = tab("All of F-Droid");
StoreActivity.java|sub.setText("add an app — Your apps decides whether it comes back");
StoreActivity.java|action.setText("✓ " + NappsAction.label(st));
StoreActivity.java|ch.setText(cat.toUpperCase(java.util.Locale.ROOT));
NappsBadges.java|out.add(new String[] {"Pinned", "signature"});
WORDS

  # D5 no in-screen Back link on the page (#74c): the system Back returns to the list.
  none_re "$(nocomment "$(cat "$ad")")" '"[^"]*\bBack\b[^"]*"' 'D5 a Back link on the app page' || fails=1

  # M1/M2 MaterializingActivity: the Global key through forLook, then the light dialog theme only in light mode, both
  # before super.onCreate. P1 PlayFetchAskActivity: the Global key through forLook before super.onCreate, then
  # GatePalette.use(look) before its design A sheet is drawn (NWP-20261217-26).
  read_before "$ma" "$GREAD" "$GTHEME" 'M1' >/dev/null || fails=1
  use_before "$pf" 'P1' >/dev/null || fails=1

  # M3 the spinner takes the look's accent, not the dark set's StatusLine.BUSY.
  b=$(nocomment "$(cat "$ma")")
  none_re "$b" 'StatusLine\.BUSY\b' 'M3 StatusLine.BUSY in MaterializingActivity' || fails=1
  one "$b" 'spin.setIndeterminateTintList(android.content.res.ColorStateList.valueOf(look.accent));' M3 >/dev/null \
    || fails=1

  [ "$nocompile" = yes ] && return 3
  [ "$fails" = 0 ] || return 1
  echo "  pins ok"
}

T0="$W/real"
tree "$T0" || { echo "FAILED: a source is missing"; exit 2; }
echo "== $NSRC + $CSRC ($CFILES)"
suite "$T0"; rc=$?
case "$rc" in
  0) ;;
  1|3) echo "FAILED"; exit 1 ;;
  *) echo "FAILED (rc $rc)"; exit 2 ;;
esac
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED: rc 1 with a --- FAIL line)"
fails=0
total=0
# mut <label> <target: a file under napps/ or chooser/ in the tree> <perl-expr> [<substring the failure output must hold>]
mut() {
  local label="$1" target="$2" expr="$3" expect="${4:-}" d rc copy
  total=$((total+1))
  d=$(mktemp -d -p "$W")
  tree "$d" || { echo "  BROKEN    $label (no tree)"; fails=$((fails+1)); return; }
  copy="$d/$target"
  [ -f "$copy" ] || { echo "  BROKEN    $label (no $target)"; fails=$((fails+1)); return; }
  cp "$copy" "$d/orig"
  perl -0pi -e "$expr" "$copy"
  if cmp -s "$copy" "$d/orig"; then echo "  INERT     $label"; fails=$((fails+1)); return; fi
  suite "$d" >"$d/out" 2>&1
  rc=$?
  if [ "$rc" = 1 ] && grep -q -- '--- FAIL' "$d/out" && { [ -z "$expect" ] || grep -qF -- "$expect" "$d/out"; }; then
    echo "  CONVICTED $label"
    grep -m1 -F -- "--- FAIL ${expect}" "$d/out" | sed 's/^/      /'
  else
    echo "  SURVIVED  $label (rc $rc)"; sed 's/^/      /' "$d/out" | head -5; fails=$((fails+1))
  fi
}
SA_=napps/StoreActivity.java; NL_=napps/NappsLook.java; AD_=napps/AppDetailActivity.java
mut 'X1 StoreActivity setTheme without the light test' $SA_ 's/if \(light\) setTheme\(/setTheme(/' 'S2 theme'
mut 'X2 StoreActivity reads the look after setContentView' $SA_ 's/(\n[ \t]*light = NappsLook\.light\([^\n]*)(.*?setContentView\(buildUi\(\)\);)/$2$1/s' 'S2'
mut 'X3 a DARK value changed' $NL_ 's/0xFF8FA3A6/0xFF8FA3A7/' 'D1 DARK muted'
mut 'X4 LIGHT warn below 4.5:1' $NL_ 's/(warn\s*= light \? )0xFF8A5A00/${1}0xFFC08A2E/' 'A1 LIGHT warn'
mut "X5 NappsLook's key misspelt" $NL_ 's/"nowhere\.gate_look"/"nowhere.gate_lok"/' 'N1'
mut "X6 MaterializingActivity's read removed" chooser/MaterializingActivity.java 's/\n[ \t]*look = GatePalette\.forLook\([^\n]*//' 'M1'
mut "X7 PlayFetchAskActivity's GatePalette.use dropped" chooser/PlayFetchAskActivity.java 's/\n[ \t]*GatePalette\.use\(look\);//' 'P1 use'
mut 'X8 a StoreActivity field back to a literal' $SA_ 's/static int BG(\s+)= NappsLook\.DARK\.bg;/static int BG${1}= 0xFF0E1214;/' 'S1'
mut 'X9 the spinner back on StatusLine.BUSY' chooser/MaterializingActivity.java 's/valueOf\(look\.accent\)/valueOf(StatusLine.BUSY)/' 'M3'
mut 'X10 applyLook removed from onCreate' $SA_ 's/\n[ \t]*applyLook\(light\);//' 'S4'
# NWP-20261209-06: direction M.
mut 'N1 the dark accent back to #4FD1C5' $NL_ 's/0xFF4FD6AC/0xFF4FD1C5/' 'D1 DARK accent'
mut 'N2 onAccent below 4.5:1 on accent' $NL_ 's/(onAccent = light \? 0xFFFFFFFF : )0xFF05281F/${1}0xFF3FA88A/' 'A3 DARK onAccent on accent'
mut 'N3 the meter amber at 79%' napps/NappsMeter.java 's/return new NappsMeter\(\(int\) Math\.max\(0, Math\.min\(1000, p\)\), amber\);/return new NappsMeter((int) Math.max(0, Math.min(1000, p)), amber || p >= 790);/' 'M1 amber'
mut 'N4 a notice not split (incompat joined to the one before)' napps/NappsBadges.java 's/if \(incompat != null\) out\.add\(new Badge\(incompat, Kind\.WARN\)\);/if (incompat != null) { if (out.isEmpty()) out.add(new Badge(incompat, Kind.WARN)); else out.set(out.size() - 1, new Badge(out.get(out.size() - 1).text + " · " + incompat, Kind.WARN)); }/' 'B1'
mut 'N5 the progress text drops the total' napps/NappsProgress.java 's/return fmtB\(Math\.min\(got, total\)\) \+ " of " \+ fmtB\(total\);/return fmtB(Math.min(got, total));/' 'P1'
mut 'N6 "Learn more" sends your-apps' $AD_ 's/openProfile\(OPEN_HELP_YOUR_APPS\)/openProfile(OPEN_YOUR_APPS)/' 'D3'
mut 'N7 AppDetailActivity exported' napps/AndroidManifest.xml 's/(android:name="\.AppDetailActivity"\s*\n\s*android:exported=")false"/${1}true"/' 'D2'
mut "N8 the Your apps line's words changed" $AD_ 's/" comes back after you sign out\."/" comes back when you sign in again."/' 'D4'
mut 'N9 "Pinned" without a cert' napps/NappsBadges.java 's/if \(signingCert != null && !signingCert\.trim\(\)\.isEmpty\(\)\) out\.add/out.add/' 'F2'
mut 'N10 a colour literal in AppDetailActivity' $AD_ 's/root\.setBackgroundColor\(p\.bg\);/root.setBackgroundColor(0xFF0B0F14);/' 'S1 a colour literal in AppDetailActivity'
mut 'N11 AppDetailActivity reads the look after super.onCreate' $AD_ 's/(\n[ \t]*light = NappsLook\.light\([^\n]*)(.*?super\.onCreate\(b\);)/$2$1/s' 'D1'
# NWP-20261223-13: the vendor source id "bitwarden" is labelled "Bitwarden repo".
mut 'N12 the bitwarden arm removed (the raw id shows)' napps/NappsBadges.java 's/\n[ \t]*case "bitwarden": return "Bitwarden repo";//' 'B5 source bitwarden'
mut 'N13 the Bitwarden repo label word changed' napps/NappsBadges.java 's/return "Bitwarden repo";/return "Bitwarden repository";/' 'B5 source bitwarden'
echo "--mutate: $((total - fails))/$total convicted"
[ "$fails" = 0 ] || { echo "FAILED: $fails mutant(s) not convicted"; exit 1; }
echo "all mutants convicted"
