#!/usr/bin/env bash
# test-add-refusal-text-java.sh [--mutate] -- nApps says a refused add on a profile over its plan in words
# (NWP-20261218-20). getApp's ERR-OVERPLAN reply ("short= used= covered= add=") used to reach the bottom bar raw.
# AddRefusalText.forReply is pure Java, so it is compiled with these cases under javac; a source check pins that
# StoreActivity.addOutcome hands every refusal to it. NWP-20261224-45: ERR-UNPARKED in words, with no code and no advice to sign out (C9-C12).
#
#   bash test-add-refusal-text-java.sh            # the cases + the source check
#   bash test-add-refusal-text-java.sh --mutate   # ... plus mutants that must each be CONVICTED by a named check
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

D=$(cd "$(dirname "$0")" && pwd)
SUT="$D/src/com/nowhere/napps/AddRefusalText.java"
APP="$D/src/com/nowhere/napps/StoreActivity.java"
[ -f "$SUT" ] && [ -f "$APP" ] || { echo "FAIL: missing AddRefusalText.java or StoreActivity.java" >&2; exit 2; }
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
# FAILS without a JDK, never skips (the CI runner is the build VM).
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac on PATH or at $HOST_JDK; this suite does not skip" >&2; exit 2
fi

mkdir -p "$W/cases/com/nowhere/napps"
cat >"$W/cases/com/nowhere/napps/AddRefusalTextCases.java" <<'JAVA'
package com.nowhere.napps;

public class AddRefusalTextCases {
    static int fails = 0;
    static void check(String name, boolean ok, String got) {
        System.out.println((ok ? "  ok    " : "  FAIL  ") + name + (ok ? "" : "  got=" + got));
        if (!ok) fails++;
    }
    static void eq(String name, String want, String got) {
        check(name, want.equals(got), got + "  want=" + want);
    }
    public static void main(String[] a) {
        String words = " — this profile is over its storage plan. Free up space or buy more storage to add apps.";
        String numbered = "ERR-OVERPLAN short=42949855 used=1096403132 covered=1073741824 add=20288547";
        String got = AddRefusalText.forReply("Maps", numbered);
        eq("C1 numbered over-plan words", "Couldn't add Maps" + words, got);
        eq("C2 bare over-plan words", "Couldn't add Maps" + words, AddRefusalText.forReply("Maps", "ERR-OVERPLAN"));
        check("C3 no reply digits", !got.matches("(?s).*[0-9].*") && !got.contains("ERR-OVERPLAN")
                && !got.contains("short=") && !got.contains("add="), got);
        eq("C4 label digits kept", "Couldn't add 2FAS" + words,
                AddRefusalText.forReply("2FAS", "ERR-OVERPLAN short=1 used=2 covered=3 add=4"));
        eq("C5 exact NOSIGNER text",
                "Couldn't add Maps — its store entry names no publisher signature to check it against, so it isn't installed.",
                AddRefusalText.forReply("Maps", "ERR-NOSIGNER"));
        eq("C6 unknown ERR unchanged", "Couldn't add Maps — ERR-INSTALL", AddRefusalText.forReply("Maps", "ERR-INSTALL"));
        eq("C7 empty reply unchanged", "Couldn't add Maps.", AddRefusalText.forReply("Maps", ""));
        eq("C8 token boundary (ERR-OVERPLANX is not over plan)", "Couldn't add Maps — ERR-OVERPLANX 5",
                AddRefusalText.forReply("Maps", "ERR-OVERPLANX 5"));
        // NWP-20261224-45
        String unp = AddRefusalText.forReply("Maps", "ERR-UNPARKED");
        eq("C9 exact UNPARKED text",
                "Couldn't add Maps — this profile still holds data from it that couldn't be set aside. Installing it now would erase that data, so it isn't installed and the data is kept.",
                unp);
        check("C10 UNPARKED shows no code and no sign-out advice", !unp.contains("ERR-")
                && !unp.toLowerCase(java.util.Locale.ROOT).contains("sign out"), unp);
        eq("C11 ERR-UNPARKEDX is not UNPARKED", "Couldn't add Maps — ERR-UNPARKEDX", AddRefusalText.forReply("Maps", "ERR-UNPARKEDX"));
        eq("C12 ERR-STAGE keeps its own text", "Couldn't add Maps — ERR-STAGE", AddRefusalText.forReply("Maps", "ERR-STAGE"));
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

# suite <AddRefusalText.java> -> 0 pass, 1 a case failed (the only code that convicts a mutant), 3 no compile.
suite() {
  local d
  d=$(mktemp -d -p "$W") || return 3
  "$JAVAC" -encoding UTF-8 -d "$d" "$1" "$W/cases/com/nowhere/napps/AddRefusalTextCases.java" >"$d/javac.out" 2>&1 \
    || { cat "$d/javac.out" >&2; return 3; }
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d" com.nowhere.napps.AddRefusalTextCases
}

# sources <StoreActivity.java> -> 0 when addOutcome's last else returns AddRefusalText.forReply(label, r) and holds
# no refusal text of its own, else 1.
sources() {
  local c
  c=$(awk '
    /static String addOutcome\(/ { in_m = 1 }
    in_m && /s = AddRefusalText\.forReply\(label, r\);/ { f++ }
    in_m && /Couldn.t add / { own++ }
    in_m && /ERR-NOSIGNER|ERR-OVERPLAN|ERR-UNPARKED/ && !/^ *\/\// { own++ }
    in_m && /^    }$/ { in_m = 0 }
    END { if (f == 1 && own == 0) print "ok"; else print "bad: forReply calls=" f+0 " own refusal text=" own+0 }
  ' "$1")
  [ "$c" = ok ] || { echo "  FAIL  S1 addOutcome delegates every refusal to AddRefusalText.forReply: $c" >&2; return 1; }
  echo "  ok    S1 addOutcome delegates every refusal to AddRefusalText.forReply"
}

echo "== $SUT"
ok=yes
suite "$SUT" || ok=no
sources "$APP" || ok=no
[ "$ok" = yes ] || { echo "FAILED"; exit 1; }
echo "ok: cases + source check"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named check -- a mutant that does not compile proves nothing)"
# mut <label> <sut|app> <the check that must FAIL> <perl-expr>
mut() {
  local label="$1" which="$2" want="$3" expr="$4" d c orig out rc
  d=$(mktemp -d -p "$W") || return 1
  if [ "$which" = app ]; then orig="$APP"; c="$d/StoreActivity.java"; else orig="$SUT"; c="$d/AddRefusalText.java"; fi
  cp "$orig" "$c"
  if ! perl -0pi -e "$expr" "$c"; then echo "  ERROR     $label -- perl failed on the mutation"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $label -- the mutation changed nothing"; return 1; fi
  if [ "$which" = app ]; then out=$(sources "$c" 2>&1); rc=$?; else out=$(suite "$c" 2>&1); rc=$?; fi
  case "$rc" in
    0) echo "  SURVIVED  $label"; return 1 ;;
    1) if [[ "$out" == *"FAIL  $want"* ]]; then echo "  convicted $label (by $want)"; return 0; fi
       echo "  WRONG     $label -- failed, but not on $want"; return 1 ;;
    *) echo "  BROKEN    $label -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "M1 the reply numbers leaked into the over-plan words" sut "C3 no reply digits" \
  's/to add apps\.";/to add apps. (" + r + ")";/' || fails=$((fails+1))
mut "M2a ERR-OVERPLAN with numbers falls to the generic text" sut "C1 numbered over-plan words" \
  's/ \|\| r\.startsWith\("ERR-OVERPLAN "\)//' || fails=$((fails+1))
mut "M2b ERR-OVERPLAN falls to the generic text" sut "C2 bare over-plan words" \
  's/if \(r\.equals\("ERR-OVERPLAN"\) \|\| r\.startsWith\("ERR-OVERPLAN "\)\)/if (false)/' || fails=$((fails+1))
mut "M3 the ERR-NOSIGNER text changed" sut "C5 exact NOSIGNER text" \
  's/so it isn.t installed\./so it was not installed./' || fails=$((fails+1))
mut "M4 the token boundary dropped (ERR-OVERPLANX)" sut "C8 token boundary" \
  's/r\.startsWith\("ERR-OVERPLAN "\)/r.startsWith("ERR-OVERPLAN")/' || fails=$((fails+1))
mut "M6 ERR-UNPARKED falls to the generic text" sut "C9 exact UNPARKED text" \
  's/"ERR-UNPARKED"\.equals\(r\)/false/' || fails=$((fails+1))
mut "M7 the UNPARKED text sends the person to sign out" sut "C10 UNPARKED shows no code and no sign-out advice" \
  's/and the data is kept\./and the data is kept. Sign out and in, then try again./' || fails=$((fails+1))
mut "M8 the UNPARKED match takes a prefix" sut "C11 ERR-UNPARKEDX is not UNPARKED" \
  's/"ERR-UNPARKED"\.equals\(r\)/r.startsWith("ERR-UNPARKED")/' || fails=$((fails+1))
mut "M9 ERR-STAGE takes the UNPARKED text" sut "C12 ERR-STAGE keeps its own text" \
  's/"ERR-UNPARKED"\.equals\(r\)/("ERR-UNPARKED".equals(r) || "ERR-STAGE".equals(r))/' || fails=$((fails+1))
mut "M5 addOutcome keeps its old raw generic text" app "S1 addOutcome delegates" \
  's/s = AddRefusalText\.forReply\(label, r\);/s = "Couldn\x27t add " + label + (r.isEmpty() ? "." : " — " + r);/' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
