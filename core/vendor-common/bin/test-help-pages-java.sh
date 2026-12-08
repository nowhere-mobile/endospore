#!/usr/bin/env bash
# test-help-pages-java.sh [--mutate] -- the in-app Help pages, run under javac (NWP-20261119-16, NWP-20261122-05).
#
# WHY THIS IS COMMITTED. Decision 2026-10-31 (docs/product-decisions.md, Part B) gives the phone a Help section:
# features and how to use them only, never what they protect (B4). Decision 2026-11-02 splits it in two page sets:
# the gate's "?" reads GateHelpPages (signing in, Gate settings, Owner settings, a locked phone) and Profile › Help
# reads HelpPages (the six session topics). Both classes hold only words (pure, java.lang only) and are compiled here
# with their cases; they pin both page lists exactly and apart, 3 to 6 steps and at most 650 characters a page, and no
# B4 word in a body, for both sets. A source check (comment lines stripped) pins the two doors: showGateHelp opens the
# combo screen (NWP-20261130-11; test-gate-help-combo-java.sh runs that screen's own cases), whose topics open in place
# (GateHelpTopic, NWP-20261208-26; the page dialog showGateHelpPage is gone) and show moreLine with no words of their
# own, and none of these reads HelpPages. Both Profile home arrays end with a
# "Help" row that runs showHelp; (Superseded by NWP-20261122-22: "Both Profile home arrays end with a "Help" row that
# runs showHelp" -- the Session tab has no menu card. Help's one door is the Settings tab's "?": the sheet's first card,
# "Help", runs showHelp and its second runs showReportIssue; a session the sheet is not offered to (a LOCAL one) runs
# showHelp from the "?" directly; showConfirm runs no showHelp and draws no sectionCard.) showHelp lists
# HelpPages.TITLES and opens a topic in place through showHelpPage, which builds its step cards from HelpPages.steps
# through HelpCards.cards, shows moreLine and runs close on Back from the first card (NWP-20261122-08,
# NWP-20261126-08); no Help method, the card screen's helpers (HELP_PAGE_HELPERS below) included, reads a profile name or a daemon reply.
# HelpCards is not compiled here: test-help-cards-java.sh runs its cases. The cases also pin Gate settings' sun/moon
# step byte for byte (NWP-20261124-15): "The sun or moon left of ? switches between light and dark, unless the owner
# has locked the look in Owner settings." (NWP-20261130-13: Owner settings no longer holds a Light mode switch), since the owner can hide the sun/moon (GateLookGlyph.OWNER_ONLY_KEY). That
# step made Gate settings 645 characters, so the page limit is 650 (it was 600 before NWP-20261124-15).
# NWP-20261126-03 (decision 2026-11-03): Store settings moved from Gate settings to Owner settings. The cases pin that
# Gate settings does not name it and that Owner settings' Lock screen clock step does, byte for byte (page 2 keeps 6
# steps). Gate settings is now 598 characters (596, plus 2 for NWP-20261130-13's "locked the look in").
# NWP-20261130-14 (decision 2026-11-06): Backup moved from Gate settings to Owner settings. The cases pin that Gate
# settings does not name it and that the same Owner settings step does, byte for byte. Owner settings is now 648.
# NWP-20261130-11 adds the log-off step to the gate's page 3, which keeps within the limit (5 steps).
# NWP-20261122-22: Report a device issue moves from Gate settings to Owner settings, joined to its System settings
# step; that page's other unpinned steps are shortened so it keeps to 6 steps and 650 characters (now 647).
# NWP-20261224-07 (decision 2026-12-03): the gate's controls moved into the gate's own shade. The cases pin Gate
# settings' first step (the shade), its Settings step and Owner settings' shield step byte for byte, the sun/moon step
# now reads "in the shade" for "left of ?", and no gate page names the top right (M18).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below;
# the version is printed first so the log proves which compiler ran.
#
#   bash test-help-pages-java.sh            # the cases and the source check
#   bash test-help-pages-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
SUT="${HELP_PAGES_SRC:-$SRC/HelpPages.java}"
GATE="${HELP_GATE_PAGES_SRC:-$SRC/GateHelpPages.java}"
CHOOSER="${HELP_CHOOSER_SRC:-$SRC/ChooserActivity.java}"
TOPIC="${HELP_GATE_TOPIC_SRC:-$SRC/GateHelpTopic.java}"
PROFILE="${HELP_PROFILE_SRC:-$SRC/ProfileActivity.java}"
CASES="$root/core/chooser/tests/help-pages/HelpPagesCases.java"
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

# suite <HelpPages.java> <GateHelpPages.java> -> 0 pass, 1 a case failed or a class is missing, 3 did not compile.
suite() {
  local src="$1" gsrc="$2" d out rc
  [ -f "$src" ] || { echo "  FAIL  HelpPages.java does not exist (the Help pages are not built)" >&2; return 1; }
  [ -f "$gsrc" ] || { echo "  FAIL  GateHelpPages.java does not exist (the gate's Help pages are not built)" >&2; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$src" "$d/src/com/nowhere/chooser/HelpPages.java"
  cp "$gsrc" "$d/src/com/nowhere/chooser/GateHelpPages.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/HelpPagesCases.java"
  if ! "$JAVAC" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then rm -rf "$d"; return 3; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.HelpPagesCases 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# method <file> <signature-regex> -> the method from its signature to its closing "    }", comment lines stripped:
# a line whose first non-blank is "*" or "/*" goes, and so does everything from "//" to the end of a line.
method() {
  awk -v sig="$2" '$0 ~ sig { on = 1 } on { print } on && /^    }$/ { exit }' "$1" \
    | sed -e '/^[[:space:]]*\(\*\|\/\*\)/d' -e 's#//.*$##'
}

# The card screen's private helpers beside showHelpPage (NWP-20261122-08). S4 reads them with showHelpPage.
HELP_PAGE_HELPERS='helpCardPicture helpCardDrop helpCardFling helpCardChips helpCardPanel helpTopicIcon'

# source_check <ChooserActivity.java> <ProfileActivity.java> <HelpPages.java> <GateHelpPages.java> <GateHelpTopic.java>
# -> 0 when the wiring holds, 1 otherwise.
source_check() {
  local chooser="$1" profile="$2" pages="$3" gatepages="$4" topic="$5" gate gatenav topicsrc home help page cardsrc h body k n lits rest settings f bad=0
  gate=$(method "$chooser" 'private void showGateHelp\\(\\)')
  gatenav=$(method "$chooser" 'private GateHelpScreen\\.Nav gateHelpNav\\(\\)')
  home=$(method "$profile" 'private void showConfirm\\(\\)')
  help=$(method "$profile" 'private void showHelp\\(\\)')
  page=$(method "$profile" 'private void showHelpPage\\(')
  [ -n "$gate" ] || { echo "  FAIL  showGateHelp not found in $chooser" >&2; return 1; }
  [ -n "$gatenav" ] || { echo "  FAIL  gateHelpNav not found in $chooser" >&2; bad=1; }
  # The gate's two Help methods, read together by S1 and S4.
  gate=$(printf '%s\n%s\n' "$gate" "$gatenav")
  # topicsrc: the in-place topic (NWP-20261208-26), comment lines and "//" tails stripped, for S1 and S4.
  [ -f "$topic" ] || { echo "  FAIL  $topic does not exist (the gate's topics do not open in place)" >&2; return 1; }
  topicsrc=$(sed -e '/^[[:space:]]*\(\*\|\/\*\)/d' -e 's#//.*$##' "$topic")
  [ -n "$home" ] || { echo "  FAIL  showConfirm not found in $profile" >&2; return 1; }
  [ -n "$help" ] || { echo "  FAIL  showHelp not found in $profile" >&2; bad=1; }
  [ -n "$page" ] || { echo "  FAIL  showHelpPage not found in $profile" >&2; bad=1; }
  # cardsrc: showHelpPage and its helpers, for S4. S3's pins read showHelpPage alone.
  cardsrc="$page"
  for h in $HELP_PAGE_HELPERS; do
    body=$(method "$profile" "private void $h\\\\(")
    [ -n "$body" ] || { echo "  FAIL  $h not found in $profile" >&2; bad=1; }
    cardsrc=$(printf '%s\n%s\n' "$cardsrc" "$body")
  done

  # S1 the gate's "?": the combo screen, whose topics open in place (GateHelpTopic) and show GateHelpPages' last line;
  # never a HelpPages (Profile's set), and no words of their own: every word is GateHelpHome's, GateHelpPages' or
  # HelpCards' (Back, Next).
  n=$(printf '%s\n' "$gate" | grep -cF 'GateHelpScreen.home(')
  [ "$n" -ge 1 ] || { echo "  FAIL  showGateHelp and its methods have no <GateHelpScreen.home(>" >&2; bad=1; }
  n=$(printf '%s\n' "$topicsrc" | grep -cF 'GateHelpPages.moreLine()')
  [ "$n" -ge 1 ] || { echo "  FAIL  GateHelpTopic has no <GateHelpPages.moreLine()>" >&2; bad=1; }
  n=$(printf '%s\n%s\n' "$gate" "$topicsrc" | grep -cE '(^|[^A-Za-z])HelpPages\.')
  [ "$n" -eq 0 ] || { echo "  FAIL  the gate's Help reads HelpPages (Profile › Help's set), not only GateHelpPages" >&2; bad=1; }
  lits=$(printf '%s\n' "$gate" | grep -o '"[^"]*"' | sort -u)
  [ -z "$lits" ] || { echo "  FAIL  showGateHelp shows its own words: $(printf '%s' "$lits" | tr '\n' ' ')" >&2; bad=1; }
  lits=$(printf '%s\n' "$topicsrc" | grep -o '"[^"]*"' | sort -u | grep -vxF -e '"\n"' -e '", "')
  [ -z "$lits" ] || { echo "  FAIL  GateHelpTopic shows its own words: $(printf '%s' "$lits" | tr '\n' ' ')" >&2; bad=1; }
  n=$(printf '%s\n%s\n' "$gate" "$topicsrc" | grep -cE 'startActivity|Intent|WebView|Uri\.|AlertDialog')
  [ "$n" -eq 0 ] || { echo "  FAIL  the gate's Help leaves the gate (an activity, a link, a dialog)" >&2; bad=1; }

  # S2 Help's door (NWP-20261122-22: it was the last row of both home arrays): the Settings tab's "?". Under
  # SettingsRows.helpSheet its sheet's first card is "Help" and index 0 runs showHelp, the other Report an issue;
  # otherwise the "?" runs showHelp itself. showConfirm runs no showHelp and draws no menu card.
  settings=$(method "$profile" 'private void showSettings\\(\\)')
  [ -n "$settings" ] || { echo "  FAIL  showSettings not found in $profile" >&2; bad=1; }
  printf '%s\n' "$settings" | perl -0ne 'exit(/if \(SettingsRows\.helpSheet\(st, offline, hasName\)\) \{\s*help\.setOnClickListener\(v -> SheetDialog\.picker\(this, new PopupSheet\.Picker\("Help and Report an issue",\s*java\.util\.Arrays\.asList\(\s*new PopupSheet\.Option\("Help", [^\n]*\n\s*new PopupSheet\.Option\("Report an issue", [^\n]*\n\s*idx -> \{ if \(idx == 0\) showHelp\(\); else showReportIssue\(\); \}\)\);\s*\} else \{\s*help\.setOnClickListener\(v -> showHelp\(\)\);\s*\}/s ? 0 : 1)' \
    || { echo "  FAIL  the Settings tab's \"?\" is not Help's door: the sheet's first card Help runs showHelp under SettingsRows.helpSheet, else the \"?\" runs showHelp" >&2; bad=1; }
  n=$(printf '%s\n' "$home" | grep -cE 'showHelp\(|sectionCard\(')
  [ "$n" -eq 0 ] || { echo "  FAIL  showConfirm runs showHelp or draws a menu card again ($n lines)" >&2; bad=1; }

  # S3 Profile › Help: the list is HelpPages.TITLES, and a topic opens in place under its row (NWP-20261126-08); its
  # cards come from HelpPages.steps through HelpCards.cards, moreLine shows under the last, and Back on the first
  # card closes the topic, so the list stays.
  for k in 'menuScreen(HelpPages.indexTitle(),' 'HelpPages.TITLES[' 'HelpPages.TITLES.length' 'showHelpPage(' \
           'finishMenuScreen(ll)'; do
    n=$(printf '%s\n' "$help" | grep -cF "$k")
    [ "$n" -ge 1 ] || { echo "  FAIL  showHelp has no <$k>" >&2; bad=1; }
  done
  for k in 'HelpPages.steps(' 'HelpCards.cards(' 'HelpPages.moreLine()' 'close.run()'; do
    n=$(printf '%s\n' "$page" | grep -cF "$k")
    [ "$n" -ge 1 ] || { echo "  FAIL  showHelpPage has no <$k>" >&2; bad=1; }
  done
  n=$(printf '%s\n' "$page" | grep -cF 'menuScreen(')
  [ "$n" -eq 0 ] || { echo "  FAIL  showHelpPage opens a screen of its own, not the topic in place" >&2; bad=1; }

  # S4 static text only: no Help method reads a profile name or a daemon reply, or joins one into a Help string.
  n=$(printf '%s\n%s\n%s\n%s\n' "$gate" "$topicsrc" "$help" "$cardsrc" \
        | grep -cE 'profileName|\bname\b|sendDaemon|daemonCmd|daemonLenReply|DaemonSocket|\breply\b|sessionType|getUserName')
  [ "$n" -eq 0 ] || { echo "  FAIL  a Help method reads a profile name or a daemon reply" >&2; bad=1; }
  n=$(printf '%s\n%s\n%s\n' "$gate" "$help" "$cardsrc" | grep -cE '[^+]\+[^+=]')
  [ "$n" -eq 0 ] || { echo "  FAIL  a Help method joins something into a Help string" >&2; bad=1; }

  # S5 HelpPages, GateHelpPages and GateHelpHome are pure: java.* only.
  for f in "$pages" "$gatepages" "$SRC/GateHelpHome.java"; do
    [ -f "$f" ] || { echo "  FAIL  $f does not exist" >&2; bad=1; continue; }
    rest=$(sed -e '/^[[:space:]]*\(\*\|\/\*\)/d' -e 's#//.*$##' "$f" | grep -E '^import ' | grep -v '^import java\.')
    n=$(sed -e '/^[[:space:]]*\(\*\|\/\*\)/d' -e 's#//.*$##' "$f" | grep -c 'android\.')
    { [ -z "$rest" ] && [ "$n" -eq 0 ]; } || { echo "  FAIL  $(basename "$f") reaches outside java.*" >&2; bad=1; }
  done
  [ "$bad" -eq 0 ]
}

# run_all <HelpPages.java> <GateHelpPages.java> <ChooserActivity.java> <ProfileActivity.java> <GateHelpTopic.java>
# -> 0 pass, 1 a check failed, 3 no compile.
run_all() {
  local rc
  echo "== $1 $2"
  suite "$1" "$2"; rc=$?
  [ "$rc" -eq 3 ] && return 3
  if source_check "$3" "$4" "$1" "$2" "$5"; then echo "source: ok"; else echo "FAILED (source)"; rc=1; fi
  return "$rc"
}

run_all "$SUT" "$GATE" "$CHOOSER" "$PROFILE" "$TOPIC"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED (rc=$rc)"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED -- a mutant that does not apply or does not compile proves nothing)"

# mut <label> <pages|gate|chooser|profile|topic> <perl-expr> -> 0 when the mutant is convicted.
mut() {
  local label="$1" which="$2" expr="$3" d orig c rc pg="$SUT" gp="$GATE" ch="$CHOOSER" pr="$PROFILE" tp="$TOPIC"
  case "$which" in
    pages) orig="$SUT" ;; gate) orig="$GATE" ;; chooser) orig="$CHOOSER" ;; profile) orig="$PROFILE" ;; topic) orig="$TOPIC" ;;
  esac
  d=$(mktemp -d -p "$W") || return 1
  c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$expr" "$c"; then
    echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1
  fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$which" in pages) pg="$c" ;; gate) gp="$c" ;; chooser) ch="$c" ;; profile) pr="$c" ;; topic) tp="$c" ;; esac
  run_all "$pg" "$gp" "$ch" "$pr" "$tp" >/dev/null 2>&1; rc=$?
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $label"; return 1 ;;
    1) echo "  CONVICTED $label"; return 0 ;;
    *) echo "  BROKEN    $label -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "M1 a title renamed" pages 's/^(\s+)"Your apps",$/$1"Apps",/m' || fails=$((fails+1))
mut "M2 two titles swapped" pages \
  's/^(\s+)"Saving and storage",\n\s+"Locking and signing out",$/$1"Locking and signing out",\n$1"Saving and storage",/m' \
  || fails=$((fails+1))
mut "M3 a body given the word secure" pages 's/tap the mode beside an app/tap the mode beside a secure app/' \
  || fails=$((fails+1))
mut "M4 a body over 650 characters" gate \
  's/("Enter your profile name and passphrase, then tap the arrow\.")/$1 . " + \"" . ("x" x 600) . "\""/e' \
  || fails=$((fails+1))
mut "M5 a page with 2 steps" pages \
  's/(\{ \/\/ page 5[^\n]*\n(?:\s*"[^\n]*\n(?:\s*\+ "[^\n]*\n)*){2})(?:\s*"[^\n]*\n(?:\s*\+ "[^\n]*\n)*)+/$1/' \
  || fails=$((fails+1))
# (Superseded by NWP-20261122-22: M6 was "the throwaway array's Help row removed"; the arrays are gone. M6, M6b and
# M6c break the door that replaced them.)
mut "M6 a LOCAL session's \"?\" opens no Help" profile \
  's/\} else \{ \/\/ a LOCAL session'"'"'s home had Help and no Report an issue\n(\s*)help\.setOnClickListener\(v -> showHelp\(\)\);/} else {\n$1help.setOnClickListener(v -> {});/ or die "M6"' \
  || fails=$((fails+1))
mut "M6b the sheet's Help card opens Report an issue" profile \
  's/idx -> \{ if \(idx == 0\) showHelp\(\); else showReportIssue\(\); \}/idx -> { if (idx == 1) showHelp(); else showReportIssue(); }/ or die "M6b"' \
  || fails=$((fails+1))
mut "M6c the Help row back on Profile home" profile \
  's/(\n(\s*)\/\/ NWP-20261213-02: no Done link\.)/\n$2sectionCard(ll, null, new String[]{"Help"}, new Runnable[]{() -> showHelp()}, false, ProfileHomeFit.CARD_GAP);$1/ or die "M6c"' \
  || fails=$((fails+1))
mut "M7 GateHelpTopic shows its own support line, not GateHelpPages.moreLine()" topic \
  's/GateHelpPages\.moreLine\(\)/"More help is on the support pages."/ or die "M7"' \
  || fails=$((fails+1))
mut "M8 \"Your apps\" added to the gate set" gate \
  's/^(\s+)"Signing in and creating a profile",$/$1"Signing in and creating a profile",\n$1"Your apps",/m or die "M8: title";
   s/^(\s+)\{ \/\/ page 1: Gate settings$/$1\{ \/\/ page 0b: Your apps\n$1    "Tap Your apps.",\n$1    "Tap an app.",\n$1    "Tap Back.",\n$1\},\n$1\{ \/\/ page 1: Gate settings/m or die "M8: page"' \
  || fails=$((fails+1))
mut "M9 GateHelpTopic pointed back at HelpPages" topic \
  's/GateHelpPages\./HelpPages./g or die "M9"' \
  || fails=$((fails+1))
mut "M10 a Gate settings step given the word secure" gate 's/join a network/join a secure network/ or die "M10"' \
  || fails=$((fails+1))
mut "M11 the Owner settings page removed" gate \
  's/^\s+"Owner settings",\n//m or die "M11: title";
   s/^\s+\{ \/\/ page 2: Owner settings\n.*?^\s+\},\n//ms or die "M11: page"' \
  || fails=$((fails+1))
mut "M12 a seventh step on a gate page" gate \
  's/^(\s+)("The gate › Lock screen clock: [^\n]*"\n\s+\+ "[^\n]*",)$/$1$2\n$1"Tap Back.",/m or die "M12"' \
  || fails=$((fails+1))
mut "M13 (G6) the sun/moon step reverted to its text before NWP-20261124-15" gate \
  's/"The sun or moon in the shade switches between light and dark, unless the owner has locked the look in "\n\s+\+ "Owner settings\.",/"The sun or moon in the shade switches between light and dark.",/ or die "M13"' \
  || fails=$((fails+1))
# NWP-20261122-22: M14 and M16 anchor on the step's new words. NWP-20261224-07 re-anchored them on "Tap Settings in
# the shade" (it said "The sliders at the top right open Settings", and before that "The gear at the top right ...").
mut "M14 Store settings named on Gate settings again" gate \
  's/"Tap Settings in the shade\. Wi-Fi: join a network\.",/"Tap Settings in the shade. Wi-Fi: join a network. Store settings: choose where profiles are saved.",/ or die "M14"' \
  || fails=$((fails+1))
mut "M15 Store settings dropped from Owner settings" gate \
  's/ Your data › Store settings and "\n\s+\+ "Backup: where profiles are saved, and how often\.",/",/ or die "M15"' \
  || fails=$((fails+1))
mut "M16 Backup named on Gate settings (case: Backup under Owner settings only)" gate \
  's/"Tap Settings in the shade\. Wi-Fi: join a network\.",/"Tap Settings in the shade. Wi-Fi: join a network. Backup: choose how often.",/ or die "M16"' \
  || fails=$((fails+1))
mut "M17 Backup dropped from Owner settings (case: GateHelpPages.body(2) has no step WANT_OWNER_STORE)" gate \
  's/Your data › Store settings and "\n(\s+)\+ "Backup: where profiles are saved, and how often\.",/Your data › Store settings: "\n${1}+ "where profiles are saved.",/ or die "M17"' \
  || fails=$((fails+1))
# NWP-20261224-07: the gate's controls are in the gate's shade, so no gate Help page names the top right again.
mut "M18 the help page naming top right again (case: no gate page names the top right)" gate \
  's/"Owner settings: the shield in the shade\. Your device passphrase opens it\.",/"Owner settings: the shield at the top right. Your device passphrase opens it.",/ or die "M18"' \
  || fails=$((fails+1))
# NWP-20261225-14: Airplane mode is a tile in the gate's shade (docs/product-decisions.md 2026-12-03), not a Settings row.
mut "M19 the Airplane mode step back as a Settings row (case: GateHelpPages.body(1) has no step WANT_GATE_AIRPLANE)" gate \
  's/"Airplane mode is a tile in the shade\. A sign-in with it on is an offline session\.",/"Airplane mode: a sign-in with it on is an offline session.",/ or die "M19"' \
  || fails=$((fails+1))
mut "M20 the shade step without Wi-Fi and Airplane mode" gate \
  's/for Wi-Fi, Airplane mode and brightness\./for brightness./ or die "M20"' \
  || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all 22 mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
