#!/usr/bin/env bash
# test-store-compat.sh [--mutate] -- the nApps store labels what this phone cannot run and says what the search cut
# (NWP-20261013-42). The daemon's search reply carries minSdk / nativecode per entry and `generated` (unix seconds) /
# `truncated` per reply; StoreActivity used to render none of them, so Get on an app needing a newer Android or
# another ABI ended in a generic installer error and a 50-capped list looked complete.
#
# StoreActivity cannot be compiled off the build host (Android classes), so its pure members, fenced by
# `BEGIN/END store-compat`, are lifted verbatim into a harness and run under javac/java.
#
# NWP-20261221-01 (backlog row "nApps: tapping "All of F-Droid" shows nothing ..."): the `BEGIN/END store-switch`
# block (listMode, the LIST_* modes, ALL_HINT) is lifted beside it, cases S1-S4. The PINS (perl, comments stripped)
# read StoreActivity.java itself, since its click handlers and reload use Android classes; each failure prints
# `PIN <name>`. P1 the All tab paints and shows the hint before focus, with no thread first; P2 it shows the keyboard
# through WindowInsets.Type.ime() inside search.post; P3 Curated paints and reloads an empty field; P4 reload paints
# through listMode and returns through the hint before a thread; P5 showAllHint clears the rows and adds ALL_HINT.
# Source mutants run the pins on a copy under the suite's one temp root.
# STORE_COMPAT_SRC=<file> runs the suite against another copy of StoreActivity.java (the origin/main check).
#
#   bash test-store-compat.sh            # the invariants
#   bash test-store-compat.sh --mutate   # ... plus mutants that must each be CONVICTED
set -uo pipefail
MUTATE=no; for a in "$@"; do [ "$a" = --mutate ] && MUTATE=yes; done
D="$(cd "$(dirname "$0")" && pwd)"
SRC="${STORE_COMPAT_SRC:-$D/src/com/nowhere/napps/StoreActivity.java}"
[ -f "$SRC" ] || { echo "no such file: $SRC" >&2; exit 2; }
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
# FAILS without a JDK, never skips (same rule as the other javac suites; the CI runner is the build VM).
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
    JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
    JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
    echo "FAIL: no javac on PATH or at $HOST_JDK; this suite does not skip" >&2; exit 2
fi
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

LIFTED="$(sed -n '/BEGIN store-compat/,/END store-compat/p' "$SRC")"
grep -q 'static String incompatReason' <<<"$LIFTED" || { echo "FAIL  no store-compat block with incompatReason in StoreActivity" >&2; exit 1; }
SWITCH="$(sed -n '/BEGIN store-switch/,/END store-switch/p' "$SRC")"
case "$SWITCH" in
    *'static int listMode('*) ;;
    *) echo "FAIL  no store-switch block with listMode in StoreActivity" >&2; exit 1 ;;
esac
LIFTED="$LIFTED
$SWITCH"

cat >"$W/T.java" <<'JAVA'
public class T {
    static int fails = 0;
    static void eq(String what, Object want, Object got) {
        boolean ok = want == null ? got == null : want.equals(got);
        System.out.println((ok ? "  ok    " : "  FAIL  ") + what + (ok ? "" : "  want=" + want + " got=" + got));
        if (!ok) fails++;
    }
    public static void main(String[] a) {
        String[] abis = {"arm64-v8a", "armeabi-v7a"};
        eq("minSdk above device", "Needs a newer Android", S.incompatReason(35, null, 34, abis));
        eq("minSdk equal device", null, S.incompatReason(34, null, 34, abis));
        eq("minSdk unset", null, S.incompatReason(0, null, 34, abis));
        eq("ABI match", null, S.incompatReason(21, new String[]{"x86", "arm64-v8a"}, 34, abis));
        eq("ABI mismatch", "Not built for this phone", S.incompatReason(21, new String[]{"x86", "x86_64"}, 34, abis));
        eq("ABI empty list", null, S.incompatReason(21, new String[0], 34, abis));
        eq("minSdk wins over ABI", "Needs a newer Android", S.incompatReason(40, new String[]{"x86"}, 34, abis));
        eq("truncated + date", "Showing the top 50 matches. Refine your search to see more.\nCatalog from 2026-10-13",
                S.searchNote(true, 1791849600L));
        eq("date only", "Catalog from 2026-10-13", S.searchNote(false, 1791849600L));
        eq("truncated only (generated 0)", "Showing the top 50 matches. Refine your search to see more.", S.searchNote(true, 0));
        eq("neither", "", S.searchNote(false, 0));
        eq("date is seconds, UTC", "Catalog from 1970-01-02", S.searchNote(false, 86400L));
        // NWP-20261221-01: the switch's list.
        eq("S1 All, empty query -> hint", S.LIST_ALL_HINT, S.listMode(true, ""));
        eq("S1 All, 1 letter -> hint", S.LIST_ALL_HINT, S.listMode(true, "a"));
        eq("S2 Curated, empty query -> curated", S.LIST_CURATED, S.listMode(false, ""));
        eq("S2 Curated, 1 letter -> curated", S.LIST_CURATED, S.listMode(false, "a"));
        eq("S3 Curated, 2 letters -> full index", S.LIST_ALL_RESULTS, S.listMode(false, "ab"));
        eq("S3 All, ' ab ' trimmed -> full index", S.LIST_ALL_RESULTS, S.listMode(true, " ab "));
        eq("S3 All, ' a ' trimmed -> hint", S.LIST_ALL_HINT, S.listMode(true, " a "));
        eq("S3 the three modes differ", 3, new java.util.HashSet<>(java.util.Arrays.asList(
                S.LIST_CURATED, S.LIST_ALL_HINT, S.LIST_ALL_RESULTS)).size());
        eq("S4 the hint names 2 letters", true, S.ALL_HINT.contains("2 letters"));
        eq("S4 the hint names F-Droid", true, S.ALL_HINT.contains("F-Droid"));
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

# run_suite <lifted-source>: compile + run against it; 0 pass, 1 a case failed, 2 it did not compile.
run_suite() {
    local dir; dir="$(mktemp -d -p "$W")"
    { echo 'class S {'; printf '%s\n' "$1"; echo '}'; } >"$dir/S.java"
    cp "$W/T.java" "$dir/T.java"
    "$JAVAC" -J-Djava.io.tmpdir="$W" -d "$dir" "$dir/S.java" "$dir/T.java" 2>"$dir/err" || { cat "$dir/err" >&2; return 2; }
    "$JAVA" -Djava.io.tmpdir="$W" -cp "$dir" T
}

# The pins: perl over StoreActivity.java with its comments stripped (strings kept). Prints `PIN <name>: <why>` per
# failure; exit 1 on any.
cat >"$W/pins.pl" <<'PERL'
use strict; use warnings;
local $/; my $f = shift; open(my $fh, '<', $f) or die "cannot read $f\n"; my $s = <$fh>;
$s =~ s{("(?:\\.|[^"\\\n])*")|('(?:\\.|[^'\\\n])')|//[^\n]*|/\*.*?\*/}{defined $1 ? $1 : defined $2 ? $2 : ""}gse;
my $bad = 0;
sub fail { print "PIN $_[0]: $_[1]\n"; $bad = 1; }
# block <text> <anchor ending at an opening brace or paren> -> the text from the anchor to its matching close.
sub block {
    my ($t, $anchor) = @_;
    my $i = index($t, $anchor); return undef if $i < 0;
    my $open = substr($anchor, -1); my $close = $open eq '{' ? '}' : ')';
    my $d = 0;
    for (my $k = $i + length($anchor) - 1; $k < length($t); $k++) {
        my $c = substr($t, $k, 1);
        $d++ if $c eq $open; $d-- if $c eq $close;
        return substr($t, $i, $k - $i + 1) if $d == 0;
    }
    return undef;
}
sub at { my ($t, $x) = @_; my $i = index($t, $x); return $i; }

my $all = block($s, 'tabAll.setOnClickListener(v -> {');
if (!defined $all) { fail('P1', 'no tabAll.setOnClickListener(v -> { handler'); fail('P2', 'no tabAll handler'); }
else {
    my @want = ('allChosen = true;', 'paintSwitch(true);', 'showAllHint()', 'requestFocus()');
    my $last = -1; my $ok = 1;
    for my $w (@want) {
        my $i = at($all, $w);
        if ($i < 0) { fail('P1', "tabAll's handler has no $w"); $ok = 0; last; }
        if ($i < $last) { fail('P1', "tabAll's handler has $w out of order"); $ok = 0; last; }
        $last = $i;
    }
    my $th = at($all, 'new Thread'); my $ps = at($all, 'paintSwitch(true);');
    fail('P1', "tabAll's handler starts a thread before paintSwitch") if $th >= 0 && ($ps < 0 || $th < $ps);
    my $post = block($all, 'search.post(');
    if (!defined $post) { fail('P2', "tabAll's handler has no search.post("); }
    elsif (at($post, 'WindowInsets.Type.ime()') < 0 || at($post, '.show(WindowInsets.Type.ime())') < 0) {
        fail('P2', "tabAll's search.post does not show WindowInsets.Type.ime()");
    }
}

my $cur = block($s, 'tabCurated.setOnClickListener(v -> {');
if (!defined $cur) { fail('P3', 'no tabCurated.setOnClickListener(v -> { handler'); }
else {
    my $a = at($cur, 'allChosen = false;'); my $p = at($cur, 'paintSwitch(false);');
    fail('P3', "tabCurated's handler has no allChosen = false;") if $a < 0;
    fail('P3', "tabCurated's handler has no paintSwitch(false);") if $p < 0;
    fail('P3', "tabCurated's handler has no reload(\"\") for an empty field") if at($cur, 'reload("")') < 0;
    fail('P3', "tabCurated's handler clears the query before it paints") if $p >= 0 && at($cur, 'search.setText("")') >= 0
        && at($cur, 'search.setText("")') < $p;
}

my $rl = block($s, 'private void reload(final String query) {');
if (!defined $rl) { fail('P4', 'no reload(final String query)'); }
else {
    my $th = at($rl, 'new Thread');
    fail('P4', 'reload starts no thread') if $th < 0;
    my $pre = $th < 0 ? $rl : substr($rl, 0, $th);
    fail('P4', 'reload does not return through showAllHint for LIST_ALL_HINT before new Thread')
        unless $pre =~ /if\s*\(\s*listMode\(allChosen, query\) == LIST_ALL_HINT\s*\)\s*\{[^{}]*showAllHint\(\);\s*return;\s*\}/;
    my $post = $th < 0 ? '' : substr($rl, $th);
    fail('P4', "reload's reply does not paint through listMode(allChosen, query)")
        if at($post, 'paintSwitch(listMode(allChosen, query) != LIST_CURATED);') < 0;
    fail('P4', "reload's reply paints from the query length") if $rl =~ /paintSwitch\(\s*query\.length\(\)/;
    fail('P4', "reload's reply does not keep the hint for a stale curated reply")
        unless $post =~ /if\s*\(\s*listMode\(allChosen, query\) == LIST_ALL_HINT\s*\)\s*\{[^{}]*showAllHint\(\);\s*return;\s*\}/;
}

my $h = block($s, 'private void showAllHint() {');
if (!defined $h) { fail('P5', 'no showAllHint()'); }
else {
    fail('P5', 'showAllHint does not call clearRows()') if at($h, 'clearRows();') < 0;
    fail('P5', 'showAllHint does not set ALL_HINT') if at($h, 'setText(ALL_HINT)') < 0;
    fail('P5', 'showAllHint adds no row to the list') if at($h, 'list.addView(') < 0;
    fail('P5', 'showAllHint leaves the status bar') if at($h, 'setStatus("")') < 0;
}
exit $bad;
PERL
command -v perl >/dev/null 2>&1 || { echo "FAIL: no perl for the source pins; this suite does not skip" >&2; exit 2; }
# pins <StoreActivity copy>: 0 pass, 1 a pin failed.
pins() { perl "$W/pins.pl" "$1"; }

rc=0
run_suite "$LIFTED" || { echo "FAIL  suite against the real block"; rc=1; }
if pins "$SRC"; then echo "  ok    pins P1-P5"; else echo "FAIL  pins against $SRC"; rc=1; fi
[ $rc -eq 0 ] || exit 1
[ "$MUTATE" = yes ] || exit 0

echo "-- mutants"
bad=0
mutant() { # <name> <sed-expr> [<case name the failure must print>]
    local m out rc; m="$(sed "$2" <<<"$LIFTED")"
    if [ "$m" = "$LIFTED" ]; then echo "  FAIL  mutant '$1' did not apply"; bad=1; return; fi
    out="$(run_suite "$m" 2>&1)"; rc=$?
    if [ $rc -eq 2 ]; then echo "  FAIL  mutant '$1' did not compile"; bad=1; return; fi
    if [ $rc -eq 0 ]; then echo "  FAIL  mutant '$1' SURVIVED"; bad=1; return; fi
    case "$out" in
        *"FAIL  ${3:-}"*) echo "  ok    mutant '$1' convicted" ;;
        *) echo "  FAIL  mutant '$1' failed, but not on '${3:-}'"; bad=1 ;;
    esac
}
# smutant <name> <perl-expr> <pin>: the pins over a mutated copy of StoreActivity.java must print `PIN <pin>`.
smutant() {
    local d out; d="$(mktemp -d -p "$W")"
    cp "$SRC" "$d/StoreActivity.java"
    perl -0pi -e "$2" "$d/StoreActivity.java"
    if cmp -s "$SRC" "$d/StoreActivity.java"; then echo "  FAIL  mutant '$1' did not apply"; bad=1; return; fi
    out="$(pins "$d/StoreActivity.java")"
    case "$out" in
        *"PIN $3"*) echo "  ok    mutant '$1' convicted ($3)" ;;
        *) echo "  FAIL  mutant '$1' SURVIVED the pins (want PIN $3)"; bad=1 ;;
    esac
}
mutant "minSdk comparison flipped" 's/minSdk > sdkInt/minSdk < sdkInt/'
mutant "minSdk off by one" 's/minSdk > sdkInt/minSdk >= sdkInt/'
mutant "ABI check ignored" 's/return "Not built for this phone"/return null/'
mutant "truncated line never shown" 's/if (truncated) sb/if (false) sb/'
mutant "generated treated as milliseconds" 's/generatedSecs \* 1000L/generatedSecs/'
# NWP-20261221-01: the switch.
mutant "listMode ignores allChosen" 's/return allChosen ? LIST_ALL_HINT : LIST_CURATED;/return LIST_CURATED;/' "S1"
mutant "listMode's 2 lowered to 1" 's/q.length() >= 2/q.length() >= 1/' "S1"
mutant "the hint loses F-Droid" 's/the full F-Droid index/the full index/' "S4"
smutant "paintSwitch(true) removed from the All tab" 's/(allChosen = true;\n[ \t]*)paintSwitch\(true\);\n[ \t]*/$1/' P1
smutant "the posted ime() show replaced by showSoftInput alone" 's/search\.post\(\(\) -> \{.*?\n[ \t]*\}\);/((android.view.inputmethod.InputMethodManager) getSystemService(INPUT_METHOD_SERVICE)).showSoftInput(search, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT);/s' P2
smutant "paintSwitch(false) removed from Curated" 's/(allChosen = false;\n[ \t]*)paintSwitch\(false\);\n[ \t]*/$1/' P3
smutant "reload paints from query.length() >= 2 again" 's/paintSwitch\(listMode\(allChosen, query\) != LIST_CURATED\);/paintSwitch(query.length() >= 2);/' P4
smutant "showAllHint no longer clears the rows" 's/(private void showAllHint\(\) \{\n)[ \t]*clearRows\(\);\n/$1/' P5
exit $bad
