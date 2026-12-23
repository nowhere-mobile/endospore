#!/usr/bin/env bash
# test-signin-home-clock-java.sh [--mutate] -- the gate times an Unlock or a Create from the tap to the switch landing,
# once, and sends it to the daemon as SIGNIN-HOME (NWP-20261211-16).
#
# WHY THIS IS COMMITTED. The backlog row "An issue report times the sign-in's restore and grant but not the whole
# sign-in: no Unlock-to-home, no user switch, so a phone's sign-in time cannot be compared end to end". SigninHomeClock
# decides whether an ACTION_USER_SWITCHED is this sign-in's landing and builds the request; a wrong decision either
# sends nothing or sends another switch's numbers (a later hand switch, a second broadcast).
#
# WHAT RUNS. SigninHomeClock.java is pure (no Android type), so it compiles under plain javac with a cases class in its
# package: a match gives the request with the right three numbers, a wrong uid stays armed, a second switch after a match
# gives null, past 120 s gives null and disarms, disarm gives null, and the kind line is 1 for a Create and 0 for an
# Unlock (NWP-20270102-17). ChooserActivity.java needs Android and cannot be
# compiled here (test-chooser-javac-whole.sh and the build host do that), so its three call sites are PINNED: roamLogin
# keeps createroamuser-total as createMs, the switch-in post arms the clock right before switchToUser and disarms it when
# the switch is refused, and the user-switch watcher asks the clock on the main thread and sends before
# handleUserSwitched, with a 5000 ms read cap.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-signin-home-clock-java.sh            # the cases and the pins
#   bash test-signin-home-clock-java.sh --mutate   # ... plus broken copies that must each FAIL them
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CLOCK0="$HERE/src/com/nowhere/chooser/SigninHomeClock.java"
ACT0="$HERE/src/com/nowhere/chooser/ChooserActivity.java"
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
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
[ -f "$CLOCK0" ] && [ -f "$ACT0" ] || { echo "FAIL: missing $CLOCK0 or $ACT0" >&2; exit 2; }

# The one temp root: every build and every mutant live inside it, and the EXIT trap removes it on every path.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

# The cases. Each prints "ok ..." or "FAIL ..."; the class exits 1 on any FAIL.
CASES=$(cat <<'JAVA'
package com.nowhere.chooser;

public class SigninHomeClockCases {
    static int bad = 0;
    static void eq(String label, String got, String want) {
        boolean same = want == null ? got == null : want.equals(got);
        if (same) System.out.println("  ok    " + label);
        else { System.out.println("  FAIL  " + label + ": got " + show(got) + ", want " + show(want)); bad++; }
    }
    static String show(String s) { return s == null ? "null" : "\"" + s.replace("\n", "\\n") + "\""; }

    public static void main(String[] a) {
        // C1 a match: tap at 1000, create 3000 ms, switchToUser at 5000, landing at 7000 -> home 6000, switch 2000.
        SigninHomeClock.arm(15, 1000, 3000, 5000, false);
        eq("C1 a match gives home, create and switch", SigninHomeClock.onSwitched(15, 7000), "SIGNIN-HOME\n15\n6000\n3000\n2000\n0\n");
        // C2 one-shot: a second switch to the same user after a match gives nothing.
        eq("C2 a second switch after a match gives null", SigninHomeClock.onSwitched(15, 7100), null);
        // C3 a switch to another user leaves the clock armed for this one.
        SigninHomeClock.arm(16, 0, 100, 200, false);
        eq("C3 a switch to another user gives null", SigninHomeClock.onSwitched(0, 300), null);
        eq("C3 ... and the clock is still armed for its user", SigninHomeClock.onSwitched(16, 300), "SIGNIN-HOME\n16\n300\n100\n100\n0\n");
        // C4 past 120 s after switchToUser: null, and disarmed.
        SigninHomeClock.arm(17, 1000, 3000, 5000, false);
        eq("C4 a landing 120001 ms after switchToUser gives null", SigninHomeClock.onSwitched(17, 5000 + 120001), null);
        eq("C4 ... and disarms the clock", SigninHomeClock.onSwitched(17, 5000 + 100), null);
        // C5 the bounds are inclusive: 0 ms and 120000 ms.
        SigninHomeClock.arm(18, 1000, 3000, 5000, false);
        eq("C5 a landing 120000 ms after switchToUser counts", SigninHomeClock.onSwitched(18, 125000), "SIGNIN-HOME\n18\n124000\n3000\n120000\n0\n");
        SigninHomeClock.arm(18, 1000, 3000, 5000, false);
        eq("C5 a landing at the switchToUser stamp counts", SigninHomeClock.onSwitched(18, 5000), "SIGNIN-HOME\n18\n4000\n3000\n0\n0\n");
        // C6 a landing stamped before switchToUser is not this sign-in's.
        SigninHomeClock.arm(19, 1000, 3000, 5000, false);
        eq("C6 a landing before switchToUser gives null", SigninHomeClock.onSwitched(19, 4999), null);
        // C7 disarm: nothing is sent.
        SigninHomeClock.arm(20, 1000, 3000, 5000, false);
        SigninHomeClock.disarm();
        eq("C7 a disarmed clock gives null", SigninHomeClock.onSwitched(20, 7000), null);
        // C8 never armed (a Resume): nothing.
        eq("C8 an unarmed clock gives null", SigninHomeClock.onSwitched(21, 7000), null);
        // C9 (NWP-20270102-17) the kind line: 1 for a Create, 0 for an Unlock, both with a create time.
        SigninHomeClock.arm(22, 1000, 3000, 5000, true);
        eq("C9 a Create ends in kind 1", SigninHomeClock.onSwitched(22, 7000), "SIGNIN-HOME\n22\n6000\n3000\n2000\n1\n");
        SigninHomeClock.arm(23, 1000, 3000, 5000, true);
        SigninHomeClock.arm(23, 1000, 3000, 5000, false);
        eq("C9 an Unlock armed over a Create ends in kind 0", SigninHomeClock.onSwitched(23, 7000), "SIGNIN-HOME\n23\n6000\n3000\n2000\n0\n");
        System.exit(bad == 0 ? 0 : 1);
    }
}
JAVA
)

# cases <SigninHomeClock.java>: compile it with the cases and run them. 0 pass, 1 a case failed, 2 it did not compile.
cases() {
  local d
  d=$(mktemp -d -p "$W") || return 2
  mkdir -p "$d/src/com/nowhere/chooser" "$d/out" || return 2
  cp "$1" "$d/src/com/nowhere/chooser/SigninHomeClock.java" || return 2
  printf '%s\n' "$CASES" > "$d/src/com/nowhere/chooser/SigninHomeClockCases.java" || return 2
  "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/out" "$d/src/com/nowhere/chooser/"*.java >&2 || { echo "  COMPILE FAILED" >&2; return 2; }
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/out" com.nowhere.chooser.SigninHomeClockCases || return 1
  return 0
}

# block <file> <first-line-literal>: from the line that is exactly the literal to the first line that is exactly "    }".
block() { awk -v want="$2" '!on && $0 == want { on = 1 } on { print } on && $0 == "    }" { exit }' "$1"; }

ROAM_SIG='    private void roamLogin(final String name, final String pw, final boolean isCreate, final String keyMode) {'
WATCH_SIG='    static void ensureUserSwitchWatcher(Context ctx) {'
CREATE_MS='            final long createMs = android.os.SystemClock.elapsedRealtime() - tRoamUser; // NWP-20261211-16: also the SIGNIN-HOME create'
CREATE_LOG='            gateTiming("createroamuser-total", createMs);'
ARM='lockGate(false); SigninHomeClock.arm(uid, tapAt, createMs, android.os.SystemClock.elapsedRealtime(), isCreate); if (!switchToUser(uid, ownedLbls)) SigninHomeClock.disarm(); finish(); });'
ASK='                final String home = SigninHomeClock.onSwitched(to, android.os.SystemClock.elapsedRealtime());'
SEND='                        String r = DaemonSocket.roundTrip(home, 5000);'
HANDLE='                    handleUserSwitched(app, to);'

# lineof <text> <exact line>: the first line number of the text that is exactly the line, or empty.
lineof() { awk -v want="$2" '$0 == want { print NR; exit }' <<<"$1"; }

# pins <ChooserActivity.java>: 0 all hold, 1 a pin failed, 2 an anchor moved.
pins() {
  local act="$1" bad=0 roam watch l1 l2 l3 l4 n
  roam=$(block "$act" "$ROAM_SIG"); watch=$(block "$act" "$WATCH_SIG")
  [ -n "$roam" ] && [ -n "$watch" ] || { echo "  EXTRACTION FAILED -- roamLogin or ensureUserSwitchWatcher" >&2; return 2; }
  # P1 createMs is the value createroamuser-total sends.
  l1=$(lineof "$roam" "$CREATE_MS"); l2=$(lineof "$roam" "$CREATE_LOG")
  if [ -n "$l1" ] && [ -n "$l2" ] && [ "$l2" = $((l1 + 1)) ]; then
    echo "  ok    P1 roamLogin keeps createroamuser-total as createMs"
  else echo "  FAIL  P1 roamLogin does not keep createroamuser-total as createMs"; bad=1; fi
  # P2 the switch-in post arms the clock right before switchToUser and disarms it on a refused switch; once in the tree.
  n=$(grep -c -F -- "$ARM" <<<"$roam")
  l3=$(grep -rlF 'SigninHomeClock.arm(' "$HERE/src" | grep -v -e '/SigninHomeClock.java$' -e '/ChooserActivity.java$' | wc -l)
  if [ "$n" = 1 ] && [ "$(grep -c -F 'SigninHomeClock.arm(' "$act")" = 1 ] && [ "$l3" = 0 ]; then
    echo "  ok    P2 the switch-in post arms the clock right before switchToUser, and disarms it on a refused switch"
  else echo "  FAIL  P2 the switch-in post does not arm the clock right before switchToUser and disarm it on a refused switch ($n)"; bad=1; fi
  # P3 the watcher asks the clock on the main thread, then sends from its thread before handleUserSwitched.
  l1=$(lineof "$watch" "$ASK"); l2=$(lineof "$watch" '                new Thread(() -> {')
  l3=$(lineof "$watch" "$SEND"); l4=$(lineof "$watch" "$HANDLE")
  if [ -n "$l1" ] && [ -n "$l2" ] && [ -n "$l3" ] && [ -n "$l4" ] && [ "$l1" -lt "$l2" ] && [ "$l2" -lt "$l3" ] && [ "$l3" -lt "$l4" ] \
     && [ "$(grep -c -F 'SigninHomeClock.onSwitched(' "$act")" = 1 ]; then
    echo "  ok    P3 the watcher asks the clock on the main thread and sends before handleUserSwitched"
  else echo "  FAIL  P3 the watcher does not ask the clock on the main thread and send before handleUserSwitched"; bad=1; fi
  return "$bad"
}

# all <clock> <activity>: 0 every case and pin holds, else non-zero.
all() {
  local rc=0
  cases "$1" || rc=1
  pins "$2" || rc=1
  return "$rc"
}

echo "== cases and pins"
if ! all "$CLOCK0" "$ACT0"; then echo "== FAIL" >&2; exit 1; fi
echo "== all cases and source pins pass"
[ "$MUTATE" = yes ] || exit 0

# mut <id> <label> <clock|act> <sed script>: a broken copy that must FAIL. A mutant that does not change its file fails
# the suite (it never ran).
fails=0
mut() {
  local id="$1" label="$2" which="$3" script="$4" d c a f o out mrc
  d=$(mktemp -d -p "$W") || exit 2
  c="$d/SigninHomeClock.java"; a="$d/ChooserActivity.java"
  cp "$CLOCK0" "$c" && cp "$ACT0" "$a" || exit 2
  case "$which" in clock) f="$c"; o="$CLOCK0" ;; act) f="$a"; o="$ACT0" ;; esac
  sed -i -e "$script" "$f"
  if cmp -s "$f" "$o"; then
    echo "  NOT APPLIED $id $label"; fails=$((fails + 1)); return
  fi
  out=$(all "$c" "$a" 2>&1); mrc=$?
  if [ "$id" = control ]; then
    if [ "$mrc" = 0 ]; then echo "  survived (control) $label"; else echo "  CONTROL FAILED $label"; printf '%s\n' "$out"; fails=$((fails + 1)); fi
    return
  fi
  if [ "$mrc" != 0 ] && grep -q '^  FAIL ' <<<"$out"; then
    echo "  convicted $id $label -- $(grep -m1 '^  FAIL ' <<<"$out" | sed 's/^  FAIL  //')"
  else
    echo "  SURVIVED $id $label"; fails=$((fails + 1))
  fi
}

echo "== mutants"
mut J1 "one-shot removed (a match does not disarm)" clock '/static synchronized String onSwitched/,/^    }/{/^        armed = false;$/d}'
mut J2 "uid test removed" clock 's/if (!armed || to != armedUid) return null;/if (!armed) return null;/'
mut J3 "expiry removed" clock 's/if (sw < 0 || sw > MAX_SWITCH_MS) return null;/if (sw < 0) return null;/'
mut J4 "switch measured from tapAt" clock 's/long sw = now - armedSwitchAt;/long sw = now - armedTapAt;/'
mut J5 "disarm does nothing" clock '/static synchronized void disarm()/,/^    }/{/^        armed = false;$/d}'
mut P1m "createMs is not createroamuser-total" act 's/            gateTiming("createroamuser-total", createMs);/            gateTiming("createroamuser-total", android.os.SystemClock.elapsedRealtime() - tRoamUser);/'
mut P2m "a refused switch leaves the clock armed" act 's/if (!switchToUser(uid, ownedLbls)) SigninHomeClock.disarm();/switchToUser(uid, ownedLbls);/'
mut P2n "the arm is deleted" act 's/ SigninHomeClock.arm(uid, tapAt, createMs, android.os.SystemClock.elapsedRealtime(), isCreate);//'
mut J6 "the kind is always an Unlock" clock 's/(armedCreate ? "1" : "0")/"0"/'
mut P2k "the arm passes Unlock for a Create" act 's/android.os.SystemClock.elapsedRealtime(), isCreate);/android.os.SystemClock.elapsedRealtime(), false);/'
mut P3m "the send runs after handleUserSwitched" act '/^                    handleUserSwitched(app, to);$/d; s/^                    if (home != null) {$/                    handleUserSwitched(app, to);\n&/'
mut control "a comment edit" clock 's/no record\./no record (control)./'
if [ "$fails" != 0 ]; then echo "== $fails mutant(s) not convicted or control failed" >&2; exit 1; fi
echo "== all mutations convicted"
