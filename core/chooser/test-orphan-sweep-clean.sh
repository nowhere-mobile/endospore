#!/usr/bin/env bash
# test-orphan-sweep-clean.sh [<chooser src dir>] [--mutate] -- the #73 parked orphan sweep sends CLEAN-STORAGE only
# for a user whose removeUser was accepted (NWP-20261011-38).
#
# WHY THIS IS COMMITTED. reapOrphanSecondaryUsers used to ignore dpm.removeUser's result and call
# cleanUserStorage(uid) either way. roamd's cleanstorage then rm -rf's /data/{system_ce,system_de,misc_ce,misc_de,
# user,user_de,media,vendor_ce,vendor_de}/<uid> before anything checks that the user is gone -- so a refused removal
# deleted a possibly LIVE user's storage. The chooser has no unit-test harness, so these are source-level checks; CI
# executes this suite and its --mutate run.
#
# NWP-20270107-26: after an Android restart without a power-off the login daemon runs on and may still save or sign out
# a user the sweep lists. The sweep asks CLAIM-LEFTOVER before each removal, asks on while the answer is "not yet", and
# reads its flags again after every wait. ColdWipeGate holds what each reply means (test-coldwipe-gate-java.sh); the
# order of the steps is checked here.
#
# HOW IT CHECKS. reapOrphanSecondaryUsers is PINNED BYTE FOR BYTE, comments included, as test-owner-conf.sh pins its
# methods: a line check on a spelling passes a commented-out step or a call split across lines. So any edit to the
# method fails here, and the pin is updated with the edit, on purpose. The line checks below the pin say WHY each
# property matters, and each has a mutation that must convict the suite. The method must occur exactly once, so a
# dead copy left in a comment cannot stand in for a changed one.
#
# NWP-20270108-20: the sweep also records a removal for the gate's restart notice (RestartNotice.java). The source
# checks look at the hook, at noteLeftoverRemoved and at the notice's callers; tests/restart-notice/
# RestartNoticeCases.java runs the pure rules, compiled here with RestartNotice.java and PopupSheet.java.
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. Exit 1 is a failed check; exit 2 is a suite that could not run (no
# JDK, a missing file, cases that do not compile), which a mutation reports as BROKEN and never as a conviction.
#
#   bash test-orphan-sweep-clean.sh            # the invariants
#   bash test-orphan-sweep-clean.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail

MUTATE=no; SRC=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SRC="$a" ;; esac; done
SRC="${SRC:-$(dirname "$0")/src/com/nowhere/chooser}"
CA="$SRC/ChooserActivity.java"
RN="$SRC/RestartNotice.java"; PS="$SRC/PopupSheet.java"
CASES="$(dirname "$0")/tests/restart-notice/RestartNoticeCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
[ -f "$CA" ] || { echo "no such file: $CA" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
# ⚠ Every match reads its input to the end: `grep -c ... >/dev/null`, never `grep -q` (see test-owner-key.sh).

# body <file> <signature fragment>: the method's lines, from its signature to the first line closing it at the class's
# method indent ("    }") -- or a marker that fails every check when the signature does not occur exactly once.
body(){ [ "$(grep -cF -- "$2" "$1")" = 1 ] || { echo "<signature not exactly once: $2>"; return; }; awk -v sig="$2" 'index($0, sig) { on = 1 } on { print } on && /^    }$/ { exit }' "$1"; }
# line <text> <fixed string>: the 1-based line of its first match, or 0.
line(){ printf '%s\n' "$1" | awk -v s="$2" 'index($0, s) && !n { n = NR } END { print n + 0 }'; }
# count <text> <fixed string>: how many lines contain it.
count(){ printf '%s\n' "$1" | grep -cF -- "$2"; }
# nth <text> <fixed string> <n>: the 1-based line of its n-th match, or 0.
nth(){ printf '%s\n' "$1" | awk -v s="$2" -v n="$3" 'index($0, s) && ++k == n { l = NR } END { print l + 0 }'; }
# rising <label> <name=line>...: every step is there, and each comes after the one before it.
rising(){ local label="$1" prev=0 p; shift
  for p in "$@"; do
    if [ "${p##*=}" -le "$prev" ]; then no "$label: \"${p%=*}\" is missing or out of order ($*)"; return; fi
    prev=${p##*=}
  done
  ok "$label"; }
# pin <name> <actual> <expected>
pin(){ if [ "$2" = "$3" ]; then ok "$1 is the pinned block"; else no "$1 differs from the pinned block"; fi; }

echo "== the pinned block (byte for byte, comments included) =="
B=$(body "$CA" 'private void reapOrphanSecondaryUsers(int keepUid)')
PIN_B=$(cat <<'PIN'
    private void reapOrphanSecondaryUsers(int keepUid) {
        if (sessionLive || signingOut || resumeBusy || loginInProgress) return; // only when truly parked at the gate
        final int run = sSweepRun.incrementAndGet();
        try {
            android.app.admin.DevicePolicyManager dpm =
                    (android.app.admin.DevicePolicyManager) getSystemService(DEVICE_POLICY_SERVICE);
            android.content.ComponentName admin = new android.content.ComponentName(this, AdminReceiver.class);
            // {the user, its questions in a row without an answer}
            final java.util.ArrayDeque<int[]> queue = new java.util.ArrayDeque<>();
            for (android.os.UserHandle u : dpm.getSecondaryUsers(admin)) queue.add(new int[] {u.getIdentifier(), 0});
            while (!queue.isEmpty()) {
                final int[] head = queue.remove();
                final int uid = head[0];
                if (uid == keepUid) continue; // the one resumable cold-locked session -> keep
                if (!userPresent(dpm, admin, uid)) continue; // gone meanwhile: its sign-out landed
                if (loginInProgress || sessionLive || signingOut || resumeBusy) return; // a login/reap/resume started mid-sweep -> stop at once
                final String reply = claimLeftover(uid);
                head[1] = ColdWipeGate.unanswered(reply) ? head[1] + 1 : 0;
                if (ColdWipeGate.sweepAsksAgain(reply, head[1])) {
                    queue.add(head); // behind the others
                    Thread.sleep(ColdWipeGate.SWEEP_ASK_PAUSE_MS);
                    if (loginInProgress || sessionLive || signingOut || resumeBusy) return; // one started during the pause
                    if (run != sSweepRun.get()) return; // a newer sweep asks on
                    continue;
                }
                if (!ColdWipeGate.sweepMayRemove(reply)) {
                    android.util.Log.i("NowhereChooser", "#73 orphan sweep: user " + uid + " stays, the daemon answered " + reply + " (NWP-20270107-26)");
                    continue;
                }
                if (loginInProgress || sessionLive || signingOut || resumeBusy) return; // one started while the daemon answered
                final android.os.UserHandle uh = android.os.UserHandle.of(uid);
                android.util.Log.i("NowhereChooser", "#73 reap orphan roam user " + uid + " (keep=" + keepUid + ")");
                boolean removed = false;
                try { removed = dpm.removeUser(admin, uh); }
                catch (Throwable t) { android.util.Log.w("NowhereChooser", "reap removeUser " + uid, t); }
                if (removed && keepUid < 0) noteLeftoverRemoved(uid);
                // NWP-20261011-38 (docs/backlog.md, "The #73 orphan sweep sends CLEAN-STORAGE for a uid whose
                // removeUser may have failed"): roamd's cleanstorage rm's this uid's FBE trees (/data/user, system_ce,
                // media, ...) without checking that the user is gone, so it runs only for a removal that was accepted.
                // After a refused or throwing removeUser the user may be LIVE: leave its storage alone. It is still a
                // secondary user, so the next parked sweep retries it.
                if (removed) cleanUserStorage(uid); // rm the per-uid CE leftovers so a reused uid can't crash system_server
                else android.util.Log.w("NowhereChooser", "#73 removeUser " + uid + " refused -- storage NOT cleaned; the next parked sweep retries");
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "reapOrphanSecondaryUsers", t);
        }
    }
PIN
)
pin "reapOrphanSecondaryUsers" "$B" "$PIN_B"

# Bc is the method with its comment lines removed, so a commented-out step reads as absent.
Bc=$(printf '%s\n' "$B" | grep -v '^[[:space:]]*//')

echo "== removeUser's result is captured, and only removeUser sets it =="
d=$(line "$Bc" 'boolean removed = false;'); r=$(line "$Bc" 'try { removed = dpm.removeUser(admin, uh); }')
if [ "$(count "$Bc" 'removed = dpm.removeUser(admin, uh);')" = 1 ] && [ "$d" -gt 0 ] && [ "$d" -lt "$r" ]; then
  ok "removeUser's result is assigned to removed, which starts false (a throw leaves it false)"
else
  no "removeUser's result is not captured (declared at $d, assigned at $r) -- the sweep cannot tell a refused removal"
fi
if [ "$(printf '%s\n' "$Bc" | grep -oF 'removed =' | wc -l)" = 2 ] && [ "$(count "$Bc" 'removeUser(')" = 1 ]; then
  ok "nothing else assigns removed, and removeUser is called once"
else
  no "removed is assigned outside its declaration and the removeUser call, or removeUser is called again"
fi

echo "== CLEAN-STORAGE runs only for a removal that was accepted =="
c=$(line "$Bc" 'if (removed) cleanUserStorage(uid);')
if [ "$(count "$Bc" 'cleanUserStorage(')" = 1 ] && [ "$c" -gt 0 ]; then
  ok "cleanUserStorage(uid) is called exactly once, under if (removed)"
else
  no "cleanUserStorage is called unconditionally, more than once, or not at all -- a refused removal's LIVE storage is rm'd"
fi
if [ "$c" -gt "$r" ]; then ok "...after removeUser has answered"; else no "cleanUserStorage comes before removeUser answers (clean $c, removeUser $r)"; fi
e=$(line "$Bc" 'else android.util.Log.w("NowhereChooser", "#73 removeUser " + uid + " refused -- storage NOT cleaned; the next parked sweep retries");')
if [ "$e" = $((c + 1)) ]; then
  ok "a refused removal logs \"#73 removeUser <n> refused\" -- the maintainer's device check reads this line"
else
  no "a refused removal is not logged as the else of the clean (clean $c, log $e)"
fi

echo "== the daemon is asked before every removal, and the flags are read after every wait (NWP-20270107-26) =="
FL='if (loginInProgress || sessionLive || signingOut || resumeBusy) return;'
ASK='final String reply = claimLeftover(uid);'; AGAIN='if (ColdWipeGate.sweepAsksAgain(reply, head[1])) {'
END='queue.add(head);'; NAP='Thread.sleep(ColdWipeGate.SWEEP_ASK_PAUSE_MS);'; NEWER='if (run != sSweepRun.get()) return;'
MAY='if (!ColdWipeGate.sweepMayRemove(reply)) {'
rising "flags, question, end of the queue, pause, flags, newer run, verdict, flags, removeUser, in this order" \
  "flags=$(nth "$Bc" "$FL" 1)" "question=$(line "$Bc" "$ASK")" "asks again=$(line "$Bc" "$AGAIN")" \
  "end of the queue=$(line "$Bc" "$END")" "pause=$(line "$Bc" "$NAP")" "flags after the pause=$(nth "$Bc" "$FL" 2)" \
  "newer run=$(line "$Bc" "$NEWER")" "verdict=$(line "$Bc" "$MAY")" "flags after the answer=$(nth "$Bc" "$FL" 3)" \
  "removeUser=$r"
if [ "$(count "$Bc" "$FL")" = 3 ] && [ "$(count "$Bc" 'if (sessionLive || signingOut || resumeBusy || loginInProgress) return;')" = 1 ]; then
  ok "all four flags are read at the start, before the question, after a pause and before the removal"
else no "a look at the flags is missing, or one of them reads fewer than four flags"; fi
if [ "$(count "$Bc" 'claimLeftover(')" = 1 ] && [ "$(count "$Bc" 'queue.add(head)')" = 1 ] && [ "$(count "$Bc" 'addFirst')" = 0 ]; then
  ok "one question per turn, and a user that waits goes behind the others"
else no "the question is not asked once per turn, or a waiting user stays at the head of the queue"; fi
v=$(line "$Bc" "$MAY"); a=$(line "$Bc" "$AGAIN")
stays(){ printf '%s\n' "$Bc" | awk -v s="$1" 'NR > s && /^                }$/ { exit } NR > s && /^                    continue;$/ { n++ } END { print n + 0 }'; }
if [ "$a" -gt 0 ] && [ "$(stays "$a")" = 1 ]; then ok "after a pause the next user is taken"; else no "the asks-again branch does not go on to the next user"; fi
if [ "$v" -gt 0 ] && [ "$(stays "$v")" = 1 ]; then ok "a reply that does not allow the removal leaves the user"; else no "a refusing reply does not leave the user"; fi
if [ "$(count "$Bc" 'head[1] = ColdWipeGate.unanswered(reply) ? head[1] + 1 : 0;')" = 1 ]; then
  ok "an answer ends the user's row of silent questions"; else no "the questions in a row without an answer are not counted per user"; fi
g=$(line "$Bc" 'if (sessionLive || signingOut || resumeBusy || loginInProgress) return;'); n=$(line "$Bc" 'final int run = sSweepRun.incrementAndGet();')
if [ "$g" -gt 0 ] && [ "$n" = $((g + 1)) ]; then ok "the run counter moves right behind the first check"; else no "the run counter is not raised right behind the first check (check $g, counter $n)"; fi
if [ "$(grep -cF 'static String claimLeftover(int uid) { return DaemonSocket.roundTrip("CLAIM-LEFTOVER\n" + uid + "\n", 15000); }' "$CA")" = 1 ]; then
  ok "claimLeftover sends CLAIM-LEFTOVER with the user id, 15 s at most"; else no "claimLeftover does not send CLAIM-LEFTOVER <uid> with a 15 s cap"; fi

echo "== a removal is recorded for the restart notice (NWP-20270108-20) =="
h=$(line "$Bc" 'if (removed && keepUid < 0) noteLeftoverRemoved(uid);')
t=$(line "$Bc" 'catch (Throwable t) { android.util.Log.w("NowhereChooser", "reap removeUser " + uid, t); }')
if [ "$(count "$Bc" 'noteLeftoverRemoved(')" = 1 ] && [ "$t" -gt "$r" ] && [ "$h" = $((t + 1)) ] && [ "$h" -lt "$c" ]; then
  ok "the notice is recorded only for an accepted removal with no kept session, before the clean"
else
  no "the notice is recorded only for an accepted removal with no kept session, before the clean (removeUser $r, catch $t, hook $h, clean $c)"
fi
N=$(body "$CA" 'static void noteLeftoverRemoved(int uid)' | grep -v '^[[:space:]]*//')
rising "a user this process created or resumed is let go first, then the removal is recorded, then the gate is asked" \
  "signature=$(line "$N" 'static void noteLeftoverRemoved(int uid) {')" "own user=$(line "$N" 'if (sCreatedThisBoot.contains(uid)) return;')" \
  "record=$(line "$N" 'sLeftoverRemoved = true;')" "gate=$(line "$N" 'final ChooserActivity g = sGate;')" \
  "UI thread=$(line "$N" 'if (g != null) g.runOnUiThread(g::refreshRestartNotice);')"
Q=$(body "$CA" 'private void refreshRestartNotice()' | grep -v '^[[:space:]]*//')
rising "the refresh reads the flag, the start count and the seven busy flags, and only then raises a held sheet" \
  "try=$(line "$Q" 'try {')" "flag=$(line "$Q" 'if (!sLeftoverRemoved) return;')" \
  "count=$(line "$Q" 'final String startCount = sysProp("sys.system_server.start_count", "");')" \
  "busy=$(line "$Q" 'boolean busy = sOwnerSession || switchingIn || loginInProgress || signingOut || resumeBusy')" \
  "going=$(line "$Q" '|| isFinishing() || isDestroyed();')" \
  "due=$(line "$Q" 'if (!RestartNotice.due(true, startCount, sRestartShownFor, showing, busy)) return;')" \
  "sheet=$(line "$Q" 'restartDialog = SheetDialog.confirmHeld(this, RestartNotice.sheet(), new Runnable[] { () -> {')" \
  "shown for=$(line "$Q" 'sRestartShownFor = startCount;')" "cleared=$(line "$Q" 'sLeftoverRemoved = false;')"
# Two of each: the declaration and Got it.
if [ "$(grep -cF 'sRestartShownFor = ' "$CA")" = 2 ] && [ "$(grep -cF 'sLeftoverRemoved = false;' "$CA")" = 2 ]; then
  ok "nothing but Got it acknowledges the notice"; else no "the notice is acknowledged outside Got it, or never"; fi
u=$(body "$CA" 'protected void onResume()')
u1=$(line "$u" '        refreshBuildWarningNotice();'); u2=$(line "$u" '        refreshRestartNotice();')
if [ "$u1" -gt 0 ] && [ "$u2" = $((u1 + 1)) ]; then ok "onResume asks for the notice"; else no "onResume does not ask for the notice"; fi
s=$(line "$(cat "$CA")" 'if (Intent.ACTION_SCREEN_ON.equals(i.getAction())) {')
s=$(tail -n +"$((s + 1))" "$CA" | awk '/^ *return;$/ { exit } { print }')
if [ "$(count "$s" '                        if (sLiveGate == ChooserActivity.this) refreshRestartNotice();')" = 1 ]; then
  ok "a screen-on of the foreground gate asks for the notice"; else no "a screen-on does not ask for the notice"; fi

echo "== the notice's rules and its sheet, run (NWP-20270108-20) =="
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else echo "FAIL: no javac on PATH and none at $HOST_JDK; this suite does not skip" >&2; exit 2; fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
[ -f "$RN" ] && [ -f "$PS" ] && [ -f "$CASES" ] || { echo "FAIL: missing $RN, $PS or $CASES" >&2; exit 2; }
mkdir "$W/classes" || exit 2
"$JAVAC" -J-XX:TieredStopAtLevel=1 -J-XX:+UseSerialGC -encoding UTF-8 -J-Djava.io.tmpdir="$W" -d "$W/classes" "$PS" "$RN" "$CASES" || { echo "FAIL: the cases do not compile" >&2; exit 2; }
cases=$("$JAVA" -XX:TieredStopAtLevel=1 -XX:+UseSerialGC -Djava.io.tmpdir="$W" -cp "$W/classes" com.nowhere.chooser.RestartNoticeCases 2>&1); rc=$?
printf '%s\n' "$cases"
bad=$(printf '%s\n' "$cases" | grep -c '^  FAIL  '); good=$(printf '%s\n' "$cases" | grep -c '^  ok    ')
if [ "$rc" -gt 1 ] || [ $((bad + good)) = 0 ] || { [ "$rc" = 1 ] && [ "$bad" = 0 ]; } || { [ "$rc" = 0 ] && [ "$bad" != 0 ]; }; then
  echo "FAIL: the cases did not run to their end (exit $rc, $good ok, $bad failed)" >&2; exit 2
fi
PASS=$((PASS + good)); FAIL=$((FAIL + bad))

# --- mutations ------------------------------------------------------------------------------------------
if [ "$MUTATE" = yes ]; then
  echo
  echo "== mutations (each MUST be convicted) =="
  M2=$(mktemp -d -p "$W") || exit 2
  mutate(){ # mutate <label> <sed script> [<file to mutate, ChooserActivity.java by default>]
    # The suite reads these three sources, so all three are copied; a failed copy, or a copy whose cases do not compile
    # or run (exit 2), is a broken mutation, never a conviction.
    local t="${3:-ChooserActivity.java}" f out why rc
    rm -rf "$M2/src"; mkdir "$M2/src" || { no "MUTATION BROKEN (mkdir): $1"; return; }
    for f in ChooserActivity.java RestartNotice.java PopupSheet.java; do
      if ! cp "$SRC/$f" "$M2/src/$f" || ! cmp -s "$SRC/$f" "$M2/src/$f"; then no "MUTATION BROKEN (copy): $1"; return; fi
    done
    f="$M2/src/$t"
    if ! sed -i "$2" "$f" 2>"$M2/err"; then no "MUTATION BROKEN (sed): $1"; return; fi
    if cmp -s "$f" "$SRC/$t"; then no "MUTATION INERT: $1"; return; fi
    out=$(TMPDIR="$W" bash "$0" "$M2/src" 2>&1); rc=$?
    if [ "$rc" = 0 ]; then no "NOT CONVICTED: $1 -- suite passes on broken code"; return; fi
    if [ "$rc" != 1 ]; then no "MUTATION BROKEN (the suite did not run, exit $rc): $1"; return; fi
    # NWP-20270107-26: the pin alone convicts any edit, so a mutant counts only when a check that says WHY fails too.
    why=$(printf '%s\n' "$out" | grep '^  FAIL' | grep -vcF 'differs from the pinned block')
    if [ "$why" -gt 0 ]; then ok "convicted: $1"; else no "CONVICTED BY THE PIN ONLY: $1 -- no check names the property"; fi
  }
  mutate "cleanUserStorage is unconditional again"             's/^\(                \)if (removed) cleanUserStorage(uid);/\1cleanUserStorage(uid); if (!removed) { }/'
  mutate "removeUser's result is dropped"                      's/^\(                \)try { removed = dpm.removeUser(admin, uh); }$/\1try { dpm.removeUser(admin, uh); }/'
  mutate "the condition is inverted"                           's/^\(                \)if (removed) cleanUserStorage(uid);/\1if (!removed) cleanUserStorage(uid);/'
  mutate "removed is forced true after the call"               's/^\(                \)try { removed = dpm.removeUser(admin, uh); }$/\1try { removed = dpm.removeUser(admin, uh); } finally { removed = true; }/'
  mutate "a throwing removeUser cleans anyway"                 's/"reap removeUser " + uid, t); }$/"reap removeUser " + uid, t); cleanUserStorage(uid); }/'
  mutate "the refused log line is dropped"                     's/^\(                \)else android.util.Log.w("NowhereChooser", "#73 removeUser " + uid + " refused.*$/\1else { }/'
  mutate "the guarded clean survives only in a comment"        's/^\(                \)if (removed) cleanUserStorage(uid);\(.*\)$/\1\/\/ if (removed) cleanUserStorage(uid);\n\1cleanUserStorage(uid); if (false) { }/'
  mutate "a dead copy of the method left in a comment"         's/^\(    \)private void reapOrphanSecondaryUsers(int keepUid) {$/\1\/* private void reapOrphanSecondaryUsers(int keepUid) { } *\/\n&/'
  I='                '
  mutate "the daemon's answer is not looked at"                "/^${I}if (!ColdWipeGate.sweepMayRemove(reply)) {\$/,/^${I}}\$/d"
  mutate "the daemon is not asked"                             "s/^${I}final String reply = claimLeftover(uid);/${I}final String reply = \"OK\";/"
  mutate "the flags are not read after the answer"             '/^ *if (loginInProgress .*started while the daemon answered$/d'
  mutate "the flags are not read after a pause"                '/^ *if (loginInProgress .*started during the pause$/d'
  mutate "it asks only once"                                   "/^${I}if (ColdWipeGate.sweepAsksAgain(reply, head\[1\])) {\$/,/^${I}}\$/d"
  mutate "no pause between two questions"                      '/^ *Thread.sleep(ColdWipeGate.SWEEP_ASK_PAUSE_MS);$/d'
  mutate "a waiting user holds up the others"                  's/^\( *\)queue\.add(head);/\1queue.addFirst(head);/'
  mutate "an older run waits on"                               '/^ *if (run != sSweepRun.get()) return;/d'
  mutate "resumeBusy is not read"                              's/if (loginInProgress || sessionLive || signingOut || resumeBusy) return;/if (loginInProgress || sessionLive || signingOut) return;/'
  # NWP-20270108-20: the restart notice
  H='if (removed \&\& keepUid < 0) noteLeftoverRemoved(uid);'
  mutate "the notice does not look at removed"                 "s/^${I}if (removed && keepUid < 0) noteLeftoverRemoved/${I}if (keepUid < 0) noteLeftoverRemoved/"
  mutate "the notice does not look at the kept session"        "s/^${I}if (removed && keepUid < 0) noteLeftoverRemoved/${I}if (removed) noteLeftoverRemoved/"
  mutate "the notice is recorded after the clean"              "/^${I}if (removed && keepUid < 0) noteLeftoverRemoved(uid);\$/d;s/^${I}else android.util.Log.w(\"NowhereChooser\", \"#73 removeUser .*refused.*\$/&\n${I}${H}/"
  mutate "a user this process created counts as lost"          '/^ *if (sCreatedThisBoot.contains(uid)) return;$/d'
  mutate "onResume does not ask for the notice"                '/^        refreshRestartNotice();/d'
  mutate "a screen-on does not ask for the notice"             '/^ *if (sLiveGate == ChooserActivity.this) refreshRestartNotice();$/d'
  mutate "Got it does not record the start count"              '/^ *sRestartShownFor = startCount;$/d'
  mutate "a sign-in does not hold the notice back"             's/busy = sOwnerSession || switchingIn || loginInProgress || /busy = sOwnerSession || switchingIn || /'
  mutate "a start count of 1 is a restart"                     's/> 1;$/> 0;/' RestartNotice.java
  mutate "an empty start count is a restart"                   's/^        if (startCount == null || /        if ("".equals(startCount)) return true;\n&/' RestartNotice.java
  mutate "it is shown again for the same start count"          's/ && !startCount.equals(shownFor)//' RestartNotice.java
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
