#!/usr/bin/env bash
# test-gate-switch-stamped.sh [--mutate] -- every gate-initiated ActivityManager .switchUser is stamped with
# markGateSwitch(), the user-switch watcher still excludes logins STRUCTURALLY, ACTION_USER_SWITCHED is still
# registered at RUNTIME rather than in the manifest (NWP-20260922-06), and the watcher stands aside while the
# session's own sign-out is under way, then re-checks (NWP-20261220-16).
#
# WHY THIS IS COMMITTED. The watcher this pins tears a session DOWN. Its whole safety rests on being able to
# tell the gate's own switches from a hand-switch, and every way of getting that wrong fails in the same
# direction: it cold-locks a HEALTHY session. That is the "100% of logins, silently" failure this repo already
# refused DISALLOW_USER_SWITCH for (docs/fleet-lock-design.md:475, "a fleet-wide brick outright"), so the
# discrimination is pinned here rather than left to whoever adds the fifth switch site.
#
# WHAT IS PINNED, all in FUNCTIONAL form (never comment text):
#   * EVERY `.switchUser(` call in ChooserActivity is preceded, within two code lines, by `markGateSwitch()`.
#     A fifth switch site added without the stamp is invisible: it compiles, it switches, and the watcher then
#     reads it as a hand-switch and tears the session down. There is no log that would say so, because from
#     the watcher's side that IS the thing it exists to do.
#   * `handleUserSwitched` still early-returns when the switch was TO a non-zero user. This is what excludes a
#     normal login, and it excludes it STRUCTURALLY -- a login switches TO the session. The alternative the
#     gate already had (the `active && cur == 0` poll in onResume) cannot make that distinction, because the
#     daemon writes .roamsession BEFORE the login switch lands, which is exactly why that branch only logs.
#     "Improving" this to also handle switches between two secondary users would re-admit the login case.
#   * The watcher still checks the gate-teardown flags (signingOut / coldLockIn / loginInProgress) as well as
#     the timestamp. Belt and braces on purpose: the timestamp is a 20 s window, a reap is not.
#   * NWP-20261220-16: the watcher decides through HandSwitchVerdict, in SignOutBegunReceiver.runHandSwitch, and
#     reads STATUS only after the verdict. javac cases (core/chooser/tests/gate-switch/HandSwitchCases.java) drive
#     the real HandSwitchVerdict and SignOutBegunReceiver: every refusal in its order, the sign-out deferral and its
#     120 s bound, the deferred re-check (a failed sign-out still cold-locks, a completed one does not, a changed
#     current user does nothing), and the receiver's uid match. Pins on ProfileActivity: doLogoffImpl's first
#     statement sends SignOutBegun, END-UNSAVED and RESTART-UNSAVED are preceded by it, every failed sign-out that
#     keeps the session sends SignOutEnded, and no COLD-LOCK send was added anywhere in the chooser.
#   * ACTION_USER_SWITCHED is registered via registerReceiver and does NOT appear in AndroidManifest.xml. The
#     NWP-20260825-19 rule: a manifest receiver gets no implicit broadcast on Android 8+ unless the action is
#     on the platform exemption list, which cost AppInstallReceiver four slices of never firing once. Moving
#     this to the manifest would be silent -- no build break, no log line, just a teardown that never runs.
#
# COMMENTS AND STRING LITERALS ARE STRIPPED before anything is matched. Without that, the `switchUser` named
# in this file's own explanatory comments would count as call sites (a false FAIL), and a `markGateSwitch()`
# written inside a comment or a log string would satisfy the stamp check (a false GREEN). Both shapes are
# probed under --mutate.
#
#   bash test-gate-switch-stamped.sh            # the invariants
#   bash test-gate-switch-stamped.sh --mutate   # ... plus mutations that must each CONVICT
#
# Text analysis plus javac cases. ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (exit 2), like the other
# javac suites: it needs bash, awk, javac and java (PATH, else the build host's JDK below).
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "unknown argument: $a" >&2; exit 2 ;; esac; done
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src/com/nowhere/chooser"
SUT="$SRC/ChooserActivity.java"
PROF="$SRC/ProfileActivity.java"
VERD="$SRC/HandSwitchVerdict.java"
RECV="$SRC/SignOutBegunReceiver.java"
CASES="$HERE/tests/gate-switch/HandSwitchCases.java"
STUBS="$HERE/tests/gate-switch/stubs"
MANIFEST="$HERE/AndroidManifest.xml"
for f in "$SUT" "$PROF" "$VERD" "$RECV" "$CASES"; do [ -f "$f" ] || { echo "FAIL: no such file: $f" >&2; exit 2; }; done
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

# --- strip comments + string/char literals, keeping line numbering intact -----------------------------------
# One pass, character by character, so a `//` inside a string and a quote inside a comment both behave.
strip_code() {
  awk '
    BEGIN { inblk = 0 }
    {
      line = $0; out = ""; i = 1; n = length(line)
      while (i <= n) {
        c = substr(line, i, 1); d = substr(line, i, 2)
        if (inblk) { if (d == "*/") { inblk = 0; i += 2 } else { i++ }; continue }
        if (d == "//") { break }
        if (d == "/*") { inblk = 1; i += 2; continue }
        if (c == "\"" || c == "'"'"'") {
          q = c; i++
          while (i <= n) {
            e = substr(line, i, 1)
            if (e == "\\") { i += 2; continue }
            if (e == q) { i++; break }
            i++
          }
          out = out " STR "
          continue
        }
        out = out c; i++
      }
      print out
    }
  ' "$1"
}

# method <file> <signature-substring>: the method from its signature line to the first line that is exactly
# "    }" (the class-member closing brace).
method() { awk -v sig="$2" 'index($0, sig) { on = 1 } on { print } on && /^    }$/ { exit }' "$1"; }

# firstline <file> <ERE>: the line number of the first match, or empty.
firstline() { grep -nE -m1 -- "$2" "$1" | cut -d: -f1; }

# cases <verdict> <receiver> <out-dir>: compile the javac cases over the given sources and run them.
cases() {
  local verd="$1" recv="$2" d="$3" st
  mkdir -p "$d/c"
  if ! "$JAVAC" -nowarn -d "$d/c" "$CASES" $(find "$STUBS" -name '*.java') "$verd" "$recv" > "$d/javac.out" 2>&1; then
    echo "  FAIL  JAVAC the cases do not compile:"; sed 's/^/          /' "$d/javac.out" | head -20
    return 1
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/c" com.nowhere.chooser.HandSwitchCases; st=$?
  return "$st"
}

suite() {  # <ChooserActivity> <ProfileActivity> <HandSwitchVerdict> <SignOutBegunReceiver> [quiet]
  local f="$1" prof="$2" verd="$3" recv="$4" quiet="${5:-}" p=0 x=0 tmp code n_sw n_ok out
  ok(){ p=$((p+1)); [ -n "$quiet" ] || printf '  ok    %s\n' "$1"; }
  no(){ x=$((x+1)); printf '  FAIL  %s\n' "$1"; }

  # The stripped source goes to a FILE, and every check greps that file. NOT `printf "$code" | grep -q`:
  # grep -q exits on its FIRST match, printf then dies of SIGPIPE, and under `set -o pipefail` the pipeline
  # reports failure -- so a pattern that IS present reads as absent. Measured while writing this: three
  # checks failed against correct source. Same family as every other trap here -- a negative result produced
  # by the harness rather than by the code under test.
  tmp=$(mktemp -d -p "$W"); code="$tmp/code.java"
  strip_code "$f" > "$code"
  local vcode="$tmp/verd.java" rcode="$tmp/recv.java" pcode="$tmp/prof.java"
  strip_code "$verd" > "$vcode"; strip_code "$recv" > "$rcode"; strip_code "$prof" > "$pcode"

  # ---- 1. every switchUser call site is stamped ------------------------------------------------------------
  n_sw=$(grep -c '\.switchUser(' "$code")
  # A control on the scanner: if the strip or the pattern stops matching, every check below passes vacuously.
  if [ "$n_sw" -ge 4 ]; then ok "found $n_sw switchUser call site(s) in code"
  else no "found only $n_sw switchUser call sites -- the scanner no longer matches, so this suite proves nothing"; fi

  # For each call-site line, look back up to 2 non-blank code lines for the stamp.
  n_ok=$(awk '
    { lines[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (lines[i] !~ /\.switchUser\(/) continue
        found = 0; back = 0
        for (j = i - 1; j >= 1 && back < 2; j--) {
          if (lines[j] ~ /^[ \t]*$/) continue
          back++
          if (lines[j] ~ /markGateSwitch\(\)/) { found = 1; break }
        }
        if (found) good++
      }
      print good + 0
    }' "$code")
  if [ "$n_ok" = "$n_sw" ]; then ok "all $n_sw switchUser site(s) stamped with markGateSwitch()"
  else no "only $n_ok of $n_sw switchUser site(s) stamped -- an unstamped switch reads as a hand-switch and tears down a healthy session"; fi

  # ---- 2. logins are excluded STRUCTURALLY ----------------------------------------------------------------
  # NWP-20261220-16: the exclusion is HandSwitchVerdict.decide's first statement now; the cases below also drive it.
  if grep -q 'if (to != 0) return NO_TEARDOWN_TO_USER;' "$vcode"; then
    ok "HandSwitchVerdict still refuses a switch TO a user first (logins excluded structurally)"
  else
    no "the 'to != 0' refusal is gone from HandSwitchVerdict -- a login switches TO the session, so the watcher would now tear one down mid-login"
  fi

  # ---- 3. the gate-teardown guards are read INSIDE handleUserSwitched --------------------------------------
  # Scoped to the method body, NOT the file. A whole-file grep was the first cut and it was a FALSE GREEN:
  # the flag NAMES still appear in their own declarations elsewhere in the class. Since NWP-20261220-16 the
  # method reads them into SignOutBegunReceiver.Guards and HandSwitchVerdict compares them.
  local body="$tmp/body.java"
  method "$code" 'private static void handleUserSwitched' > "$body"
  if [ "$(grep -c . "$body")" -ge 10 ]; then ok "extracted handleUserSwitched ($(grep -c . "$body") lines)"
  else no "could not extract handleUserSwitched -- the method moved or was renamed, so every guard check below is vacuous"; fi

  local miss="" guard
  for guard in sGateSwitchAt signingOut coldLockIn loginInProgress sOwnerSession; do
    grep -q "$guard" "$body" || miss="$miss $guard"
  done
  if [ -z "$miss" ]; then ok "handleUserSwitched still reads the gate-switch stamp AND all four gate flags"
  else no "not read inside handleUserSwitched:$miss -- the watcher can fire during the gate's own teardown"; fi

  # ---- 3c. coldLockIn is read through its SWITCH_COVER_MS window (NWP-20260923-03, G4) ----------------------
  # An idle cold lock can now be REVOKED while it queues for the worker slot, and a revoked lock leaves coldLockIn
  # set. Read unbounded, that stale flag vetoes a LATER legitimate hand-switch teardown and leaves the session
  # CE-unlocked. ⚠ NAMES ARE NOT ENOUGH (second review): the declaration `boolean coldLockLive = coldLockIn && ...`
  # satisfies a name check on its own. Pin the VALUE handed on: the Guards built in the method must carry
  # coldLockLive, and no other line in the method may read coldLockIn (\b keeps coldLockInAt out of it).
  local guard_line bare_reads
  guard_line=$(grep -E 'new SignOutBegunReceiver\.Guards\(' "$body" | head -1 | sed 's/^[[:space:]]*//')
  bare_reads=$(grep -E '\bcoldLockIn\b' "$body" | grep -vc 'boolean coldLockLive = coldLockIn')
  if grep -q 'SWITCH_COVER_MS' "$body" && grep -qE 'Guards\(since, signingOut, coldLockLive, loginInProgress, sOwnerSession\)' <<<"$guard_line" && [ "$bare_reads" = 0 ]; then
    ok "handleUserSwitched hands on coldLockIn only through its SWITCH_COVER_MS window"
  else no "handleUserSwitched does not hand on coldLockIn through its window (guards: '$guard_line', bare reads: $bare_reads) -- a revoked lock's stale flag vetoes a later hand-switch teardown"; fi

  # ---- 3b. the teardown goes through the DAEMON, not straight to phase 2b ----------------------------------
  # doColdLock is only the device-owner half. Calling it directly skips stopMediad, the .coldlock marker and the
  # .roamsession removal, and it means the uid has to be guessed. The VERB is a string literal, and strip_code
  # replaces every literal with " STR " -- so this check reads the RAW method. The doColdLock check below stays on
  # the stripped body, where a mention in a comment must NOT count.
  local raw="$tmp/raw.java"
  method "$f" 'private static void handleUserSwitched' > "$raw"
  if grep -q 'pollDaemon("COLD-LOCK' "$raw"; then
    ok "the teardown is handed to the daemon (COLD-LOCK), so the proven path runs"
  else
    no "handleUserSwitched no longer sends COLD-LOCK -- a direct doColdLock is only phase 2b and leaves the FBE key pinned, the hard-wipe inert and .roamsession behind"
  fi
  if grep -qE 'doColdLock\(|firstSecondaryUid\(' "$body"; then
    no "handleUserSwitched calls doColdLock/firstSecondaryUid directly -- that is the half-teardown this slice was corrected for"
  else
    ok "handleUserSwitched does not call doColdLock or firstSecondaryUid itself"
  fi

  # ---- 4. runtime registration, NOT the manifest -----------------------------------------------------------
  if grep -q 'ACTION_USER_SWITCHED' "$code"; then
    ok "ACTION_USER_SWITCHED is referenced in code (runtime registration)"
  else
    no "ACTION_USER_SWITCHED is not referenced in code -- the watcher cannot be registered at runtime"
  fi
  if [ -f "$MANIFEST" ]; then
    if grep -q 'USER_SWITCHED' "$MANIFEST"; then
      no "ACTION_USER_SWITCHED appears in AndroidManifest.xml -- a manifest receiver gets no implicit broadcast on Android 8+ (NWP-20260825-19) and would silently never fire"
    else
      ok "ACTION_USER_SWITCHED is absent from the manifest (runtime-only, per NWP-20260825-19)"
    fi
    if grep -qF '<receiver android:name=".SignOutBegunReceiver" android:exported="false"/>' "$MANIFEST"; then
      ok "R_MANIFEST SignOutBegunReceiver is declared, not exported (PrefsLiveReceiver's form)"
    else no "R_MANIFEST SignOutBegunReceiver is not declared as a non-exported receiver"; fi
  fi

  # ---- 5. NWP-20261220-16: the watcher decides through HandSwitchVerdict, before STATUS ---------------------
  # handleUserSwitched only supplies Android: it calls runHandSwitch, and its one STATUS read is the Env's
  # statusActive. runHandSwitch decides before it ever calls statusActive.
  local rh="$tmp/rh.java" l_dec l_st
  method "$rcode" 'static String runHandSwitch(' > "$rh"
  l_dec=$(firstline "$rh" 'HandSwitchVerdict\.decide\(')
  l_st=$(firstline "$rh" 'env\.statusActive\(\)|finish\(')
  if grep -q 'SignOutBegunReceiver\.runHandSwitch(to, new SignOutBegunReceiver\.Env()' "$body" \
     && [ "$(grep -c 'pollDaemon("STATUS' "$raw")" = 1 ] \
     && grep -qF '@Override public boolean statusActive() { return "ACTIVE".equals(pollDaemon("STATUS\n").trim()); }' "$raw" \
     && ! grep -q 'HandSwitchVerdict' "$body" \
     && [ -n "$l_dec" ] && [ -n "$l_st" ] && [ "$l_dec" -lt "$l_st" ]; then
    ok "P_STATUS_AFTER_VERDICT handleUserSwitched decides through runHandSwitch / HandSwitchVerdict before pollDaemon(STATUS)"
  else no "P_STATUS_AFTER_VERDICT the watcher reads STATUS before HandSwitchVerdict decides, or decides outside runHandSwitch (decide line '$l_dec', status line '$l_st')"; fi
  local gv gc
  gv=$(grep -oE 'GATE_SWITCH_GRACE_MS = [0-9_]+' "$vcode" | head -1 | sed -E 's/.*= //' | tr -d _)
  gc=$(grep -oE 'GATE_SWITCH_GRACE_MS = [0-9_]+' "$code" | head -1 | sed -E 's/.*= //' | tr -d _)
  if [ -n "$gv" ] && [ "$gv" = "$gc" ]; then ok "P_GRACE HandSwitchVerdict's GATE_SWITCH_GRACE_MS equals ChooserActivity's ($gv)"
  else no "P_GRACE HandSwitchVerdict's GATE_SWITCH_GRACE_MS ($gv) is not ChooserActivity's ($gc)"; fi

  # ---- 6. NWP-20261220-16: the session's sign-out sends SignOutBegun first -------------------------------
  local dl="$tmp/dl.java" first l_begin l_logout
  method "$pcode" 'private void doLogoffImpl(final boolean forInstall)' > "$dl"
  first=$(sed -n '2,$p' "$dl" | grep -v '^[[:space:]]*$' | head -1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  l_begin=$(firstline "$prof" 'SignOutBegunReceiver\.sendBegun\(this\); // NWP-20261220-16: FIRST')
  l_logout=$(firstline "$prof" 'os\.write\("LOGOUT')
  if [ "$first" = 'SignOutBegunReceiver.sendBegun(this);' ] && [ "$(grep -c 'sendBegun' "$dl")" = 1 ] \
     && [ -n "$l_begin" ] && [ -n "$l_logout" ] && [ "$l_begin" -lt "$l_logout" ]; then
    ok "P_BEGIN_FIRST doLogoffImpl's first statement sends SignOutBegun, before the LOGOUT write"
  else no "P_BEGIN_FIRST doLogoffImpl's first statement is not the SignOutBegun send (first: '$first')"; fi
  local m verb rawm cm lb lw bad=""
  for m in 'private void endUnsaved(String msg, boolean offline)|END-UNSAVED' 'private void restartUnsaved()|RESTART-UNSAVED'; do
    verb="${m#*|}"; rawm="$tmp/un.java"; cm="$tmp/unc.java"
    method "$prof" "${m%|*}" > "$rawm"; strip_code "$rawm" > "$cm"
    lb=$(firstline "$cm" '^[[:space:]]*SignOutBegunReceiver\.sendBegun\(this\);')
    lw=$(firstline "$rawm" "sendDaemon\\(\"$verb")
    if [ -z "$lb" ] || [ -z "$lw" ] || [ "$lb" -ge "$lw" ]; then bad="$bad $verb(begin)"; fi
    grep -q 'if (err != null) SignOutBegunReceiver.sendEnded(this);' "$cm" || bad="$bad $verb(end)"
  done
  if [ -z "$bad" ]; then ok "P_UNSAVED_BEGIN END-UNSAVED and RESTART-UNSAVED are preceded by SignOutBegun, and a refusal sends SignOutEnded"
  else no "P_UNSAVED_BEGIN / P_FAILURE_END not held for:$bad"; fi

  # ---- 7. every failed sign-out that keeps the session sends SignOutEnded ------------------------------------
  # The branches that set loggingOff = false in doLogoffImpl (the Q067 refusal and the failed seal) and in
  # watchRestart (no restart came). Each must send SignOutEnded within its 3 preceding code lines; else the watcher
  # waits out the 120 s before a later hand-switch is judged.
  local wr="$tmp/wr.java" n_off n_end
  method "$pcode" 'private void watchRestart()' > "$wr"
  read -r n_off n_end < <(cat "$dl" "$wr" | awk '
    { lines[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (lines[i] !~ /loggingOff = false;/) continue
        off++; back = 0
        for (j = i - 1; j >= 1 && back < 3; j--) {
          if (lines[j] ~ /^[ \t]*$/) continue
          back++
          if (lines[j] ~ /SignOutBegunReceiver\.sendEnded\(this\);/) { good++; break }
        }
      }
      print off + 0, good + 0
    }')
  if [ "$n_off" = 3 ] && [ "$n_end" = 3 ]; then
    ok "P_FAILURE_END all 3 failed-sign-out branches (loggingOff = false) send SignOutEnded"
  else no "P_FAILURE_END only $n_end of $n_off failed-sign-out branches send SignOutEnded (expected 3 of 3)"; fi

  # ---- 8. no COLD-LOCK send was added -----------------------------------------------------------------------
  # Three on origin/main before this slice: the watcher's, reparkAfterFailedResume's and Profile > Lock's.
  local n_cl=0 g
  for g in "$SRC"/*.java; do
    case "$(basename "$g")" in ChooserActivity.java|ProfileActivity.java|SignOutBegunReceiver.java) continue ;; esac
    n_cl=$(( n_cl + $(grep -c '"COLD-LOCK\\n"' "$g") ))
  done
  for g in "$f" "$prof" "$recv"; do n_cl=$(( n_cl + $(grep -c '"COLD-LOCK\\n"' "$g") )); done
  if [ "$n_cl" = 3 ]; then ok "P_COLD_LOCK_SENDS the chooser still has exactly 3 COLD-LOCK sends"
  else no "P_COLD_LOCK_SENDS the chooser has $n_cl COLD-LOCK sends, not 3 -- a send was added or removed"; fi

  # ---- 9. the javac cases over the real HandSwitchVerdict and SignOutBegunReceiver --------------------------
  out=$(cases "$verd" "$recv" "$tmp/j"); local jrc=$?
  if [ "$jrc" = 0 ]; then ok "javac cases: $(printf '%s\n' "$out" | tail -1 | sed 's/^ *ok *//')"
  else printf '%s\n' "$out" | grep -E 'FAIL' ; x=$((x+1)); fi

  [ -n "$quiet" ] || printf '  -- %d ok, %d failed\n' "$p" "$x"
  rm -rf "$tmp"
  [ "$x" -eq 0 ]
}

echo "gate-switch stamping: $SUT"
"$JAVAC" -version 2>&1 | sed 's/^/  /'
suite "$SUT" "$PROF" "$VERD" "$RECV" || FAILED=1

if [ "$MUTATE" = yes ]; then
  echo
  echo "mutations (each must CONVICT):"
  mtmp=$(mktemp -d -p "$W")
  # mutate <label> <target: act|prof|verd|recv> <sed program> [expect: convict|survive|<CHECK NAME>]
  # A named expectation requires that check's own FAIL line, not just any failure.
  mutate() {
    local label="$1" target="$2" prog="$3" expect="${4:-convict}" src mf out rc
    case "$target" in act) src="$SUT" ;; prof) src="$PROF" ;; verd) src="$VERD" ;; recv) src="$RECV" ;; esac
    mf="$mtmp/$(basename "$src")"
    sed -E "$prog" "$src" > "$mf"
    if cmp -s "$src" "$mf"; then printf '  SKIP  %-60s mutation was a NO-OP\n' "$label"; MFAIL=1; return; fi
    local a="$SUT" pr="$PROF" v="$VERD" r="$RECV"
    case "$target" in act) a="$mf" ;; prof) pr="$mf" ;; verd) v="$mf" ;; recv) r="$mf" ;; esac
    out=$(suite "$a" "$pr" "$v" "$r" quiet 2>&1); rc=$?
    rm -f "$mf"
    if [ "$expect" = survive ]; then
      if [ "$rc" = 0 ]; then printf '  ok    %-60s survived (as required)\n' "$label"
      else printf '  XX    %-60s CONVICTED (should have survived)\n' "$label"; MFAIL=1; fi
      return
    fi
    if [ "$rc" = 0 ]; then printf '  XX    %-60s SURVIVED\n' "$label"; MFAIL=1; return; fi
    if grep -q 'FAIL  JAVAC' <<<"$out"; then printf '  XX    %-60s did not COMPILE (not a conviction)\n' "$label"; MFAIL=1; return; fi
    if [ "$expect" != convict ] && ! grep -qE "FAIL  $expect( |$)" <<<"$out"; then
      printf '  XX    %-60s failed, but not by %s\n' "$label" "$expect"; MFAIL=1; return
    fi
    printf '  ok    %-60s convicted%s\n' "$label" "$([ "$expect" = convict ] || echo " by $expect")"
  }
  # The actual regression this exists to catch: a switch site loses its stamp.
  mutate 'a switchUser site loses markGateSwitch()' act 's@^( *)markGateSwitch\(\); // NWP-20260922-06.*$@\1// removed@'
  # The guards that stop this firing on a HEALTHY path. Since NWP-20261220-16 they are compared in HandSwitchVerdict.
  mutate 'the 20s gate-switch grace window is neutered' verd 's@if \(sinceGateSwitchMs < GATE_SWITCH_GRACE_MS\) return NO_TEARDOWN_GATE_SWITCH;@@' V_GATE_SWITCH
  mutate 'the gate-teardown flag test is neutered'      verd 's@if \(signingOut\) return NO_TEARDOWN_SIGNING_OUT;@@' V_ORDER_FLAGS
  mutate 'the four flags lose their order'              verd 's@if \(ownerSession\) return NO_TEARDOWN_OWNER;@@; s@(if \(signingOut\) return NO_TEARDOWN_SIGNING_OUT;)@if (ownerSession) return NO_TEARDOWN_OWNER;\n        \1@' V_ORDER_FLAGS
  # G4 (NWP-20260923-03): the window is dropped, so coldLockIn is read unbounded again. Anchored to the
  # coldLockLive line: the window's second line is byte-identical at applySigningOutUi.
  mutate 'coldLockIn read UNBOUNDED again (G4 window removed)' act '/boolean coldLockLive = coldLockIn/{n;s@.*@                            ;@}'
  mutate 'the guards carry bare coldLockIn again'          act 's@Guards\(since, signingOut, coldLockLive,@Guards(since, signingOut, coldLockIn,@'
  mutate 'the cold-lock term is dropped from the guards'   act 's@Guards\(since, signingOut, coldLockLive, @Guards(since, signingOut, false, @'
  # The P0 an adversarial pass caught before the PR: tearing down with phase 2b alone.
  mutate 'teardown reverts to a direct doColdLock'      act 's@String reply = pollDaemon\("COLD-LOCK.*$@doColdLock(app, 1); String reply = "";@'
  # The structural login exclusion is removed.
  mutate 'the "to != 0" login exclusion is removed'  verd 's@if \(to != 0\) return@if (to < 0) return@'
  # A stamp that exists only inside a COMMENT must NOT satisfy the check (the false-green shape).
  mutate 'the stamp is demoted to a comment'         act 's@^( *)markGateSwitch\(\);@\1// markGateSwitch();@'
  # ...and the mirror image: a `switchUser` mentioned only in a COMMENT must not be counted as a call site.
  mutate 'a switchUser named in a new comment (must SURVIVE)' act 's@^(public class ChooserActivity.*)$@// a comment mentioning am.switchUser( here must not count\n\1@' survive
  # NWP-20261220-16: M1-M7.
  mutate 'M1 the sign-out refusal dropped'           verd 's@if \(sinceSignOutBegunMs >= 0 && sinceSignOutBegunMs < SIGN_OUT_GRACE_MS\) return DEFER_SIGNOUT;@@' V_SIGNOUT_RECENT
  mutate 'M2 the sign-out grace compared the wrong way' verd 's@sinceSignOutBegunMs < SIGN_OUT_GRACE_MS@sinceSignOutBegunMs <= SIGN_OUT_GRACE_MS@' V_SIGNOUT_BOUNDARY
  mutate 'M2b the sign-out grace inverted'           verd 's@sinceSignOutBegunMs < SIGN_OUT_GRACE_MS@sinceSignOutBegunMs > SIGN_OUT_GRACE_MS@' V_SIGNOUT_RECENT
  mutate 'M3 the SignOutBegun send moved after the LOGOUT write' prof '/SignOutBegunReceiver\.sendBegun\(this\); \/\/ NWP-20261220-16: FIRST/d; s@^( *)os\.flush\(\); +// progress; the seal runs behind it\.$@&\n\1SignOutBegunReceiver.sendBegun(ProfileActivity.this);@' P_BEGIN_FIRST
  mutate 'M3b the SignOutBegun send moved after END-UNSAVED' prof '/sendBegun\(this\); \/\/ NWP-20261220-16: before the END-UNSAVED write/d; s@^( *)(final String r = sendDaemon\("END-UNSAVED\\n"\);)$@\1\2\n\1SignOutBegunReceiver.sendBegun(this);@' P_UNSAVED_BEGIN
  mutate 'M4 STATUS read before the verdict'         recv 's@^(    static String runHandSwitch\(int to, Env env\) \{)$@\1\n        env.statusActive();@' P_STATUS_AFTER_VERDICT
  mutate 'M4b handleUserSwitched reads STATUS itself first' act 's@^( *)SignOutBegunReceiver\.runHandSwitch\(to, new@\1if (!"ACTIVE".equals(pollDaemon("STATUS\\n").trim())) return;\n&@' P_STATUS_AFTER_VERDICT
  mutate 'M5 the receiver ignores the uid on an end' recv 's@if \(sSignOutBegunAt == NONE \|\| uid != sSignOutUid\) return false;@if (sSignOutBegunAt == NONE) return false;@' R_UID_MATCH
  mutate 'M5b the receiver stamps any uid'           recv 's@^( *)if \(uid <= 0\) return false;$@\1if (uid < -1) return false;@' R_UID_MATCH
  mutate 'M6 DEFER_SIGNOUT returns without the re-check' recv 's@if \(sDeferPending\) return v;@if (true) return v;@' D_FAILED_SIGNOUT_RECHECK
  mutate 'M7a the failed seal sends no SignOutEnded' prof '/sendEnded\(this\); \/\/ NWP-20261220-16: the seal failed/d' P_FAILURE_END
  mutate 'M7b the Q067 refusal sends no SignOutEnded' prof '/sendEnded\(this\); \/\/ NWP-20261220-16: refused, so the watcher/d' P_FAILURE_END
  mutate 'M7c a failed restart sends no SignOutEnded' prof '/sendEnded\(this\); \/\/ NWP-20261220-16: no restart/d' P_FAILURE_END
  mutate 'M7d an unsaved refusal sends no SignOutEnded' prof 's@if \(err != null\) SignOutBegunReceiver\.sendEnded\(this\);@@' P_UNSAVED_BEGIN
  mutate 'a sendBegun named in a comment (must SURVIVE)' prof 's@^(    private void doLogoffImpl\(final boolean forInstall\) \{)$@    // SignOutBegunReceiver.sendBegun(this); in a comment must not count\n\1@' survive
  echo
  [ "${MFAIL:-0}" = 0 ] && echo "ALL MUTATIONS BEHAVED" || { echo "PROBLEM: a mutation did not behave"; FAILED=1; }
fi

exit "${FAILED:-0}"
