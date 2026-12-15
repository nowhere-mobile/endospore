#!/usr/bin/env bash
# test-owner-groups-java.sh [--mutate] -- Owner settings regrouped into four groups behind a tile home, under javac
# (NWP-20261211-14).
#
# WHY THIS IS COMMITTED. docs/product-decisions.md (2026-11-20, option 2) regroups Owner settings: a home of four tiles,
# Lines & calls (SIM lines, Inbox, Compose, Lock screen notices, Mobile data), The gate (Appearance, Lock screen clock),
# Your data (Store settings, Backup) and This phone (Device passphrase, System settings, Report a device issue), with
# Leave nowhere below them, alone. Each tile opens its group's page; Back returns to the home, and Back to gate stays
# the one place that clears the owner session. Before this slice buildOwnerMenu was eleven rows in one stack, with
# Inbox, Compose and Lock screen notices behind a "Messages & calls" submenu (buildMessagesCallsMenu).
#
# OwnerGroups.java and GatePalette.java are pure java: compiled as-is with core/chooser/tests/owner-groups/
# OwnerGroupsCases.java, which checks every destination of today's menu is placed exactly once (COVER), the group and
# row order (ORDER), the decided words byte for byte (WORDS), the icon names (ICON_MAP), the thirteen B3 palette roles
# (PALETTE) and the LIGHT contrast of the new text roles (CONTRAST). The PINS check what javac cannot run here, in
# ChooserActivity.java with its comments stripped: buildOwnerMenu dispatches on ownerGroup (P1), Back to gate clears
# ownerSessionPass and ownerGroup (P2), the verify success sets ownerGroup = null before buildOwnerMenu() (P3), no
# buildMessagesCallsMenu is left (P4), the Inbox, Compose and Lock screen notices Backs set LINES (P5), each row
# action is drawn once (P6), the two notices are on the home only (P7), a tile and a page's Back set ownerGroup (P8),
# the icons are drawn from OwnerGroups at 26dp and 22dp in accent (P9), and the vectors hold their paths (V1). The
# gate's help (GateHelpPages, GateHelpHome) names each moved row with its group, "This phone › Device passphrase",
# because the home shows only the four tiles (H1).
#
# NWP-20261230-12 (docs/product-decisions.md 2026-12-13): This phone gains a fourth row, relay (Call relay (beta)), the
# owner's call-relay switch. OwnerGroups.ADDED lists it, and COVER places TODAY plus ADDED exactly once each. The row
# is hidden unless the daemon answers GET-RELAY-OWNER with "0" or "1", so the tile's line does not name it; its show
# rule and screen are pinned by test-relay-switch-java.sh (U7-U11).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-owner-groups-java.sh            # the cases and the pins
#   bash test-owner-groups-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRCDIR="$root/core/chooser/src/com/nowhere/chooser"
ACT="$SRCDIR/ChooserActivity.java"
GRP="$SRCDIR/OwnerGroups.java"
PAL="$SRCDIR/GatePalette.java"
DRAW="$root/core/chooser/res/drawable"
HELP="$SRCDIR/GateHelpPages.java"
HELPHOME="$SRCDIR/GateHelpHome.java"
CASES="$root/core/chooser/tests/owner-groups/OwnerGroupsCases.java"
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

# count <text> <fixed-string> -> how many lines hold the string (the string goes through the environment)
count() {
  printf '%s\n' "$1" | S="$2" awk 'index($0, ENVIRON["S"]) { n++ } END { print n+0 }'
}

# exactly <text> <fixed-string> <want> <pin> <what> -> rc 1 when the count is not want
exactly() {
  local n
  n=$(count "$1" "$2")
  [ "$n" = "$3" ] || { echo "--- FAIL $4: $5: $n lines hold: $2 -- want $3" >&2; return 1; }
}

# cases <OwnerGroups.java> <GatePalette.java> -> 0 pass, 1 a case failed, 3 the classes or the cases did not compile
cases() {
  local d
  d=$(mktemp -d -p "$W")
  cp "$1" "$d/OwnerGroups.java"; cp "$2" "$d/GatePalette.java"; cp "$CASES" "$d/OwnerGroupsCases.java"
  "$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$W" -d "$d" "$d/OwnerGroups.java" "$d/GatePalette.java" \
    "$d/OwnerGroupsCases.java" >&2 || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d" com.nowhere.chooser.OwnerGroupsCases >&2 || return 1
}

# The fourteen row actions, each drawn once by buildOwnerHome and buildOwnerGroup together.
ACTIONS=(
  'row = osRow(p, key, "SIM lines", "Bind a SIM to the profile(s) it belongs to", v -> setContentView(buildBindingScreen()));'
  'v -> setContentView(buildOwnerInboxScreen()));'
  'v -> setContentView(buildOwnerComposeScreen(null, -1)));'
  'v -> setContentView(buildNoticeNumberScreen()));'
  'v -> setContentView(buildOwnerMobileDataScreen()));'
  'row = osRow(p, key, GateLookCopy.ROW, GateLookCopy.ROW_SUB, v -> setContentView(buildGateLookScreen()));'
  'v -> setContentView(buildGateClockScreen()));'
  'storeBackTo = () -> setContentView(buildOwnerMenu()); storeOnSaved = storeBackTo; setContentView(buildStoreScreen());'
  'v -> setContentView(buildOwnerBackupScreen()));'
  'v -> setContentView(buildOwnerChangePassScreen()));'
  'v -> standDownForOwner());'
  'v -> setContentView(buildReportScreen()));'
  'row = osRow(p, key, RelayOwnerSwitch.ROW, RelayOwnerSwitch.ROW_SUB, v -> setContentView(buildRelayOwnerScreen()));'
  'View leave = osRow(p, null, "Leave nowhere", "Go back to the stock Android this phone shipped with", v -> setContentView(buildLeaveScreen()));'
)
LINES_BACK='ll.addView(ownerBack("Back", v -> { ownerGroup = OwnerGroups.LINES; setContentView(buildOwnerMenu()); }), new LinearLayout.LayoutParams(MATCH, WRAP));'
# vector <name> <stroke width> <path>... : the vectors the frames draw (V1)
VECTORS=(
  'ic_gate_back|2|M15,5l-7,7l7,7'
  'ic_gate_chevron|2|M9,5l7,7l-7,7'
  'ic_gate_message|1.8|M4,5h16v11H8l-4,4z'
  'ic_owner_lines|1.8|M7,3h7l4,4v14H7z|M10,12h5v5h-5z'
  'ic_owner_gate|1.8|M3,12a9,9 0 1,0 18,0a9,9 0 1,0 -18,0|M12,7v5l3,2'
  'ic_owner_data|1.8|M7,18a4,4 0 0,1 -0.6,-8a6,6 0 0,1 11.5,1.5A3.3,3.3 0 0,1 17.5,18z'
  'ic_owner_phone|1.8|M8.5,2.5h7a2.5,2.5 0 0,1 2.5,2.5v14a2.5,2.5 0 0,1 -2.5,2.5h-7a2.5,2.5 0 0,1 -2.5,-2.5V5a2.5,2.5 0 0,1 2.5,-2.5z|M10.5,18.5h3'
  'ic_owner_compose|1.8|M4,20l4,-1l11,-11l-3,-3L5,16z'
  'ic_owner_bell|1.8|M6,16V11a6,6 0 0,1 12,0v5l1.5,2h-15z|M10,20.5h4'
  'ic_owner_bars|1.8|M7,20V9M12,20V5M17,20v-7'
)

# The Owner settings rows the gate's help names, each with its group (H1): "<group>|<row label>".
HELP_ROWS=(
  'This phone|Device passphrase'
  'This phone|System settings'
  'This phone|Report a device issue'
  'Lines & calls|SIM lines'
  'The gate|Lock screen clock'
  'Your data|Store settings'
  'Your data|Backup'
)

# helptext <java file>... -> the displayed text: every string literal outside the comments, joined in file order
helptext() {
  local h
  for h in "$@"; do nocomment "$(cat "$h")"; done | perl -0ne 'my $t = ""; $t .= $1 while /"((?:[^"\\]|\\.)*)"/g; print $t'
}

# suite <ChooserActivity.java> <OwnerGroups.java> <GatePalette.java> <drawable dir> <GateHelpPages.java>
# -> 0 pass, 1 a case or a pin failed, 2 a source is missing, 3 the classes did not compile. Only 1 convicts a mutant.
suite() {
  local f="$1" grp="$2" pal="$3" dr="$4" hp="$5" rc x all menu home group verify tile row icon top m n v spec name width paths p help g fails=0
  for x in "$f" "$grp" "$pal" "$CASES" "$hp" "$HELPHOME"; do [ -f "$x" ] || { echo "  missing $x" >&2; return 2; }; done
  [ -d "$dr" ] || { echo "  missing $dr" >&2; return 2; }
  cases "$grp" "$pal"; rc=$?
  case "$rc" in 0) ;; 1) fails=1 ;; 3) echo "  the classes or the cases did not compile" >&2; return 3 ;; *) return 2 ;; esac

  all=$(nocomment "$(cat "$f")")
  menu=$(nocomment "$(body "$f" '    private View buildOwnerMenu() {')")
  home=$(nocomment "$(body "$f" '    private View buildOwnerHome() {')")
  group=$(nocomment "$(body "$f" '    private View buildOwnerGroup(String id) {')")
  verify=$(nocomment "$(body "$f" '    private View buildOwnerVerifyScreen(final int dest) {')")
  tile=$(nocomment "$(body "$f" '    private View osTile(GatePalette p, String id) {')")
  row=$(nocomment "$(body "$f" '    private View osRow(GatePalette p, String key, String label, String subtitle, View.OnClickListener onClick) {')")
  icon=$(nocomment "$(body "$f" '    private android.widget.ImageView osIcon(GatePalette p, String name) {')")
  top=$(nocomment "$(body "$f" '    private LinearLayout osPage(String back, View.OnClickListener onBack, String title, String sub) {')")
  for x in menu home group verify tile row icon top; do
    [ -n "${!x}" ] || { echo "--- FAIL P0: the $x member is not in $f" >&2; fails=1; }
  done

  # P1 buildOwnerMenu draws the page ownerGroup names: the home for null, else that group.
  [ "$(printf '%s\n' "$menu" | sed -n 2p | sed 's/^ *//')" = 'return ownerGroup == null ? buildOwnerHome() : buildOwnerGroup(ownerGroup);' ] \
    && [ "$(printf '%s\n' "$menu" | wc -l)" = 3 ] \
    || { echo "--- FAIL P1: buildOwnerMenu is not the one dispatch on ownerGroup: $(printf '%s\n' "$menu" | sed -n 2p)" >&2; fails=1; }

  # P2 the home's "Gate" back (it said "Back to gate"; NWP-20261122-22) clears the owner session and the page, then shows the gate; nothing else in Owner settings does.
  exactly "$home" 'LinearLayout ll = osPage("Gate", v -> { ownerSessionPass = null; ownerGroup = null; setContentView(gateView); },' 1 P2 'the Gate back on the home' || fails=1
  exactly "$group$tile$row$top" 'ownerSessionPass = null' 0 P2 'a group page clears the owner session' || fails=1

  # P3 the verify success sets ownerGroup = null before buildOwnerMenu(): a verify always opens the home.
  exactly "$verify" 'else { ownerGroup = null; setContentView(buildOwnerMenu()); }' 1 P3 'the verify success' || fails=1
  exactly "$verify" 'buildOwnerMenu()' 1 P3 'buildOwnerMenu() in the verify' || fails=1

  # P4 the Messages & calls submenu is gone.
  exactly "$all" 'buildMessagesCallsMenu' 0 P4 'the old submenu' || fails=1

  # P5 Inbox, Compose and Lock screen notices return to Lines & calls.
  exactly "$all" "$LINES_BACK" 3 P5 'Backs to Lines & calls' || fails=1
  for m in '    private View buildOwnerInboxScreen() {' \
           '    private View buildOwnerComposeScreen(final String prefill, final int arrivedSub, final long arrivedWhen) {' \
           '    private View buildNoticeNumberScreen() {'; do
    x=$(nocomment "$(body "$f" "$m")")
    exactly "$x" "$LINES_BACK" 1 P5 "${m#    private View }" || fails=1
    exactly "$x" 'ownerBack("Back", v -> setContentView(buildOwnerMenu()))' 0 P5 "${m#    private View } Back to the home" || fails=1
  done

  # P6 each row action is drawn once, by the home or a group page; the rows follow OwnerGroups.rows(id).
  for x in "${ACTIONS[@]}"; do exactly "$home$group" "$x" 1 P6 'a row action' || fails=1; done
  for x in sim inbox compose notices mobiledata appearance clock store backup passphrase system report relay; do
    exactly "$group" "case \"$x\":" 1 P6 "the $x row" || fails=1
  done
  exactly "$group" 'for (String key : OwnerGroups.rows(id)) {' 1 P6 'the rows in OwnerGroups order' || fails=1
  exactly "$group" 'buildLeaveScreen' 0 P6 'Leave nowhere inside a group' || fails=1

  # P7 the two notices are on the home only: their helpers can consume markers, so a page never calls them.
  exactly "$home" 'GateLockToken.addNotice(this, notes, MUTED);' 1 P7 'the gate-lock notice on the home' || fails=1
  exactly "$home" 'GateBiometricRemove.addNotice(this, notes, MUTED);' 1 P7 'the biometric notice on the home' || fails=1
  exactly "$group$tile$row$top$menu" 'addNotice(' 0 P7 'a notice off the home' || fails=1

  # P8 a tile opens its group; a group page's Back opens the home.
  exactly "$tile" 'tile.setOnClickListener(v -> { ownerGroup = id; setContentView(buildOwnerMenu()); });' 1 P8 'the tile' || fails=1
  exactly "$group" 'LinearLayout ll = osPage("Owner settings", v -> { ownerGroup = null; setContentView(buildOwnerMenu()); },' 1 P8 'the page Back' || fails=1

  # P9 the icons come from OwnerGroups: 26dp on a tile, 22dp on a row, tinted accent.
  exactly "$tile" 'android.widget.ImageView icon = osIcon(p, OwnerGroups.tileIcon(id));' 1 P9 'the tile icon' || fails=1
  exactly "$tile" 'tile.addView(icon, new LinearLayout.LayoutParams(dp(26), dp(26)));' 1 P9 'the tile icon size' || fails=1
  exactly "$row" 'android.widget.ImageView icon = key == null ? null : osIcon(p, OwnerGroups.rowIcon(key));' 1 P9 'the row icon' || fails=1
  exactly "$row" 'LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(22), dp(22));' 1 P9 'the row icon size' || fails=1
  exactly "$icon" 'icon.setImageResource(id); icon.setColorFilter(p.accent);' 1 P9 'the accent tint' || fails=1

  # V1 every vector: 24dp, viewport 24, white stroke of its width, no fill, its paths in order.
  for spec in "${VECTORS[@]}"; do
    name=${spec%%|*}; x=${spec#*|}; width=${x%%|*}; paths=${x#*|}
    v="$dr/$name.xml"
    [ -f "$v" ] || { echo "--- FAIL V1: no $name.xml" >&2; fails=1; continue; }
    m=$(cat "$v")
    for x in 'android:width="24dp"' 'android:height="24dp"' 'android:viewportWidth="24"' 'android:viewportHeight="24"'; do
      exactly "$m" "$x" 1 V1 "$name" || fails=1
    done
    n=$(count "$m" '<path')
    exactly "$m" 'android:strokeColor="#FFFFFFFF"' "$n" V1 "$name white stroke" || fails=1
    exactly "$m" 'android:fillColor="#00000000"' "$n" V1 "$name no fill" || fails=1
    exactly "$m" "android:strokeWidth=\"$width\"" "$n" V1 "$name stroke width" || fails=1
    x=$(printf '%s\n' "$m" | sed -n 's/.*android:pathData="\([^"]*\)".*/\1/p' | paste -sd'|' -)
    [ "$x" = "$paths" ] || { echo "--- FAIL V1: $name paths: got $x, want $paths" >&2; fails=1; }
  done

  # H1 the gate's help names each of these rows only after its group, in the same sentence: "Your data › Store
  # settings and Backup" names both. A row named without its group is a row the home does not show.
  help=$(helptext "$hp" "$HELPHOME")
  for spec in "${HELP_ROWS[@]}"; do
    g=${spec%%|*}; x=${spec#*|}
    n=$(G="$g" L="$x" perl -e 'my $t = join "", <STDIN>; my $n = () = $t =~ /\Q$ENV{L}\E/g; print $n' <<<"$help")
    m=$(G="$g" L="$x" perl -e 'my $t = join "", <STDIN>; my $n = () = $t =~ /\Q$ENV{G} › \E[^.:]*?\Q$ENV{L}\E/g; print $n' <<<"$help")
    [ "$n" -ge 1 ] && [ "$n" = "$m" ] \
      || { echo "--- FAIL H1: the help names $x $n time(s), $m of them after \"$g ›\"" >&2; fails=1; }
  done

  [ "$fails" = 0 ] || return 1
  echo "  pins ok"
}

echo "== $ACT"
suite "$ACT" "$GRP" "$PAL" "$DRAW" "$HELP" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED: rc 1 with the named --- FAIL line)"
fails=0
# mut <label> <target: act|grp|pal|help> <perl-expr> <the assertion that must convict it> [pass]
# "pass" marks the control: it must change the copy and the suite must still pass.
mut() {
  local label="$1" target="$2" expr="$3" expect="$4" want="${5:-fail}" d rc src copy
  d=$(mktemp -d -p "$W")
  cp "$ACT" "$d/ChooserActivity.java"; cp "$GRP" "$d/OwnerGroups.java"; cp "$PAL" "$d/GatePalette.java"
  cp "$HELP" "$d/GateHelpPages.java"
  case "$target" in
    act) src="$ACT"; copy="$d/ChooserActivity.java" ;;
    grp) src="$GRP"; copy="$d/OwnerGroups.java" ;;
    pal) src="$PAL"; copy="$d/GatePalette.java" ;;
    help) src="$HELP"; copy="$d/GateHelpPages.java" ;;
  esac
  perl -0pi -e "$expr" "$copy"
  if cmp -s "$copy" "$src"; then echo "  INERT     $label"; fails=$((fails+1)); return; fi
  suite "$d/ChooserActivity.java" "$d/OwnerGroups.java" "$d/GatePalette.java" "$DRAW" "$d/GateHelpPages.java" >"$d/out" 2>&1; rc=$?
  if [ "$want" = pass ]; then
    if [ "$rc" = 0 ]; then echo "  PASSES    $label (control)"; else
      echo "  BROKEN    $label (control, rc $rc)"; sed 's/^/      /' "$d/out" | head -5; fails=$((fails+1)); fi
    return
  fi
  if [ "$rc" = 1 ] && grep -qF -- "--- FAIL $expect" "$d/out"; then
    echo "  CONVICTED $label"
    grep -m1 -F -- "--- FAIL $expect" "$d/out" | sed 's/^/      /'
  else
    echo "  SURVIVED  $label (rc $rc)"; sed 's/^/      /' "$d/out" | head -5; fails=$((fails+1))
  fi
}
mut 'Z1 backup dropped from DATA' grp 's/case DATA: return new String\[\] \{"store", "backup"\};/case DATA: return new String[] {"store"};/' 'COVER backup'
mut 'Z2 store in two groups' grp 's/\{"passphrase", "system", "report", "relay"\}/{"passphrase", "system", "report", "relay", "store"}/' 'COVER store'
mut 'Z3 inbox after compose' grp 's/\{"sim", "inbox", "compose", "notices", "mobiledata"\}/{"sim", "compose", "inbox", "notices", "mobiledata"}/' 'ORDER lines'
mut 'Z4 leave inside PHONE' grp 's/\{"passphrase", "system", "report", "relay"\}/{"passphrase", "system", "report", "relay", "leave"}/' 'COVER leave'
mut 'Z5 Back to gate keeps ownerGroup' act 's/ownerSessionPass = null; ownerGroup = null; setContentView\(gateView\);/ownerSessionPass = null; setContentView(gateView);/' 'P2'
mut 'Z6 the verify success keeps ownerGroup' act 's/else \{ ownerGroup = null; setContentView\(buildOwnerMenu\(\)\); \}/else setContentView(buildOwnerMenu());/' 'P3'
mut 'Z7 buildOwnerMenu always the home' act 's/return ownerGroup == null \? buildOwnerHome\(\) : buildOwnerGroup\(ownerGroup\);/return buildOwnerHome();/' 'P1'
mut "Z8 Inbox's Back to the home" act 's/(private View buildOwnerInboxScreen\(\) \{.*?)ownerBack\("Back", v -> \{ ownerGroup = OwnerGroups\.LINES; setContentView\(buildOwnerMenu\(\)\); \}\)/${1}ownerBack("Back", v -> setContentView(buildOwnerMenu()))/s' 'P5'
mut 'Z9 LIGHT dangerText 0xFFE08A70' pal 's/(dangerText = light \? )0xFFB3401B/${1}0xFFE08A70/' 'CONTRAST dangerText'
mut 'Z10 relay dropped from PHONE' grp 's/\{"passphrase", "system", "report", "relay"\}/{"passphrase", "system", "report"}/' 'COVER relay'
mut 'I1 the lines and gate tile icons swapped' grp 's/case LINES: return "ic_owner_lines";\n(\s*)case GATE: return "ic_owner_gate";/case LINES: return "ic_owner_gate";\n${1}case GATE: return "ic_owner_lines";/' 'ICON_MAP tile'
mut 'I2 the sim row icon removed' grp 's/\n\s*case "sim": return "ic_owner_lines";//' 'ICON_MAP row sim'
mut 'H1 Device passphrase named without This phone' help 's/"This phone › Device passphrase: /"Device passphrase: /' 'H1'
mut 'H2 Store settings and Backup named without Your data' help 's/ Your data › Store settings and "/ Store settings and "/' 'H1'
# NWP-20261122-22: the step moved to the Owner settings page and joined the System settings step, where it reads
# "This phone › Report a device issue: system logs, ..." (it read "Owner settings › This phone › Report a device
# issue" on the Gate settings page).
mut 'H3 Report a device issue named without its group' help 's/ This phone › Report a device issue: / Report a device issue: /' 'H1'
mut 'C1 a comment edit (control)' act 's/(    private View buildOwnerMenu\(\) \{\n)/$1        \/\/ a comment the suite must not see\n/' '' pass
[ "$fails" = 0 ] || { echo "FAILED: $fails mutant(s) not convicted"; exit 1; }
echo "all mutants convicted"
