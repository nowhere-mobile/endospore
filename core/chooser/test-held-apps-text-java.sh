#!/usr/bin/env bash
# test-held-apps-text-java.sh [--mutate] -- NWP-20261218-18: Apps this device is holding names the held apps in one
# comma-separated sentence; the per-app Release rows stay.
#
# WHY. Chester, 2026-11-15: the screen's one bulleted line per held app was "a pointed long list"; "Can we make this a
# comma separated list". The backlog row is "\"Apps this device is holding\" lists each held app on its own bulleted
# line, and again as one Release row per app ...". The Release rows are a per-app choice and do not change.
#
# THE RULE (HeldAppsText.join): the labels in the given order, joined by ", ", with no "and" before the last one and
# nothing added before or after. A label that holds a comma is kept verbatim. An empty list gives "": showHeldApps then
# keeps its two empty-state texts. showHeldApps adds one period after the joined labels.
#
# WHAT RUNS. HeldAppsText.java (pure Java) is compiled under javac with the cases below and RUN: C1 one app, C2 two,
# C3 many, C4 a label with a comma, C5 an empty list, C6 the separator constant.
# WHAT IS PINNED BY ANCHOR (ProfileActivity cannot be compiled off the build host): P1 showHeldApps writes
# HeldAppsText.join(heldLabels) and one period into the body; P2 heldLabels holds appLabel(pkg) for each pkg of held, in
# order; P3 the held body draws no bullet; P4 both empty-state texts are unchanged; P5 the Release rows, "Release all
# <n> apps" and its n > 1 condition are unchanged.
#
# --mutate: each mutant must apply, compile, and fail the assertion it names (M1-M7 below).
#
# What this does NOT prove: the screen on a handset. The merger checks it on lynx with two held apps.
#
#   bash test-held-apps-text-java.sh            # the cases and the pins
#   bash test-held-apps-text-java.sh --mutate   # ... plus mutants that must each be CONVICTED
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src/com/nowhere/chooser"
HAT="$SRC/HeldAppsText.java"
PA="$SRC/ProfileActivity.java"
MUTATE=0
for a in "$@"; do
  if [ "$a" = "--mutate" ]; then MUTATE=1; fi
done

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-held-apps-text-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "test-held-apps-text-java: FAIL -- the pins need python3" >&2; exit 2; }
[ -f "$PA" ] || { echo "test-held-apps-text-java: FAIL -- $PA is missing" >&2; exit 2; }

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

CASES="$W/HeldAppsTextCases.java"
cat > "$CASES" <<'JAVA'
package com.nowhere.chooser;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;

public class HeldAppsTextCases {
    static int fails = 0;

    static void eq(String id, List<String> in, String want) {
        String got = HeldAppsText.join(in);
        if (want.equals(got)) {
            System.out.println("  ok    " + id);
        } else {
            System.out.println("FAIL " + id + ": join(" + in + ") = [" + got + "], want [" + want + "]");
            fails++;
        }
    }

    public static void main(String[] a) {
        eq("C1 one app", Arrays.asList("Maps"), "Maps");
        eq("C2 two apps, in order, no \"and\"", Arrays.asList("Maps", "Mail"), "Maps, Mail");
        eq("C3 many apps, in order", Arrays.asList("Maps", "Mail", "Music", "Notes", "Camera"),
                "Maps, Mail, Music, Notes, Camera");
        eq("C4 a label with a comma is kept verbatim", Arrays.asList("Notes, private", "Maps"),
                "Notes, private, Maps");
        eq("C5 an empty list gives no sentence", Collections.<String>emptyList(), "");
        if (", ".equals(HeldAppsText.SEP)) {
            System.out.println("  ok    C6 the separator is \", \"");
        } else {
            System.out.println("FAIL C6 the separator is [" + HeldAppsText.SEP + "], want [, ]");
            fails++;
        }
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

cases() { # cases <HeldAppsText.java>: 0 pass, 1 a case failed, 2 did not compile
  local hat=$1 cls rc
  cls=$(mktemp -d -p "$W") || return 2
  if [ ! -f "$hat" ]; then
    echo "FAIL C0: $hat is missing"
    rm -rf "$cls"; return 2
  fi
  if ! "$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$W" -d "$cls" "$hat" "$CASES" >"$cls/javac.log" 2>&1; then
    echo "FAIL C0: HeldAppsText does not compile"; sed 's/^/    /' "$cls/javac.log"
    rm -rf "$cls"; return 2
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$cls" com.nowhere.chooser.HeldAppsTextCases; rc=$?
  rm -rf "$cls"
  [ "$rc" -eq 0 ] && return 0 || return 1
}

pins() { # pins <ProfileActivity.java>: 0 pass, 1 a pin failed
  python3 -I - "$1" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"\n    private void showHeldApps\(\) \{\n.*?\n    \}\n", src, re.S)
if not m:
    print("FAIL P0: showHeldApps was not found"); sys.exit(1)
b = m.group(0)
fails = 0
def ok(cond, msg):
    global fails
    if cond:
        print("  ok    " + msg)
    else:
        print("FAIL " + msg); fails += 1
# The held branch of the body: from `if (!held.isEmpty()) {` to `} else if (ran) {`.
i = b.find("if (!held.isEmpty()) {"); j = b.find("} else if (ran) {", i)
held = b[i:j] if i >= 0 and j > i else ""
ok(bool(held), "P0 the held branch of the body is found")
ok('sb.append(HeldAppsText.join(heldLabels)).append(".\\n");' in held,
   "P1 the body is HeldAppsText.join(heldLabels) and one period")
ok(re.search(r"java\.util\.List<String> heldLabels = new java\.util\.ArrayList<>\(\);\s*"
             r"for \(String pkg : held\) heldLabels\.add\(appLabel\(pkg\)\);", held) is not None,
   "P2 heldLabels holds appLabel(pkg) for each pkg of held, in order")
ok("\\u2022" not in held and "\u2022" not in held, "P3 the held body draws no bullet")
ok('body.setText("Nothing is held from this device right now." + "\\n\\n"' in b,
   "P4 the ran empty state is unchanged")
ok('body.setText("Nothing recorded yet." + "\\n\\n"' in b, "P4 the not-run empty state is unchanged")
ok('labels[i] = "Release " + appLabel(pkg);' in b and "sectionCard(ll, null, labels, actions, false);" in b,
   "P5 one Release row per held app")
ok(re.search(r'if \(n > 1\) \{\s*sectionCard\(ll, null, new String\[\]\{"Release all " \+ n \+ " apps"\}', b)
   is not None, "P5 Release all <n> apps, from two apps")
sys.exit(1 if fails else 0)
PY
}

suite() { # suite <HeldAppsText.java> <ProfileActivity.java>
  local rc=0 c
  cases "$1"; c=$?
  [ "$c" -eq 0 ] || rc=$c
  pins "$2" || { [ "$rc" -eq 0 ] && rc=1; }
  return "$rc"
}

out=$(suite "$HAT" "$PA"); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAILED"; exit 1; fi
echo "PASSED"
[ "$MUTATE" -eq 1 ] || exit 0

bad=0
mut() { # mut <name> <hat|pa> <perl expression> <the FAIL line that must convict>
  local name=$1 which=$2 expr=$3 want=$4 orig m hat pa o r d
  if [ "$which" = hat ]; then orig=$HAT; else orig=$PA; fi
  m=$(mktemp -p "$W" --suffix=.java) || { bad=1; return; }
  cp "$orig" "$m"
  perl -0pi -e "$expr" "$m"
  if cmp -s "$m" "$orig"; then
    echo "  FAIL  mutant did not apply: $name"; bad=1; rm -f "$m"; return
  fi
  hat=$HAT; pa=$PA
  if [ "$which" = hat ]; then hat=$m; else pa=$m; fi
  # The cases need the class named HeldAppsText in a file of that name.
  if [ "$which" = hat ]; then
    d=$(mktemp -d -p "$W"); cp "$m" "$d/HeldAppsText.java"; hat="$d/HeldAppsText.java"
  fi
  o=$(suite "$hat" "$pa"); r=$?
  rm -f "$m"
  if [ "$r" -eq 2 ]; then
    echo "  FAIL  mutant did not compile (not a conviction): $name"; bad=1
  elif [ "$r" -ne 0 ] && [[ "$o" == *"FAIL $want"* ]]; then
    echo "  ok    convicted by $want: $name"
  elif [ "$r" -ne 0 ]; then
    echo "  FAIL  convicted, but not by $want: $name"; printf '%s\n' "$o" | grep '^FAIL' | sed 's/^/    /'; bad=1
  else
    echo "  FAIL  survived: $name"; bad=1
  fi
}

mut "M1 the separator is changed" hat 's/static final String SEP = ", ";/static final String SEP = " - ";/' "C2"
mut "M2 the order is reversed" hat 's/sb\.append\(labels\.get\(i\)\);/sb.append(labels.get(labels.size() - 1 - i));/' "C2"
mut "M3 an empty list produces a sentence" hat \
  's/(        StringBuilder sb = new StringBuilder\(\);)/        if (labels.isEmpty()) return "No apps are held.";\n$1/' "C5"
mut "M4 an \"and\" before the last label" hat \
  's/if \(i > 0\) sb\.append\(SEP\);/if (i > 0) sb.append(i == labels.size() - 1 ? " and " : SEP);/' "C2"
mut "M5 showHeldApps draws one bullet line per app again" pa \
  's/sb\.append\(HeldAppsText\.join\(heldLabels\)\)\.append\("\.\\n"\);/for (String l : heldLabels) sb.append("\\u2022 ").append(l).append("\\n");/' "P1"
mut "M6 the labels are added in reverse order" pa \
  's/for \(String pkg : held\) heldLabels\.add\(appLabel\(pkg\)\);/for (String pkg : held) heldLabels.add(0, appLabel(pkg));/' "P2"
mut "M7 the per-app Release rows are dropped" pa \
  's/labels\[i\] = "Release " \+ appLabel\(pkg\);/labels[i] = "Release";/' "P5"

if [ "$bad" -eq 0 ]; then echo "PASSED (mutants)"; else echo "FAILED (mutants)"; exit 1; fi
