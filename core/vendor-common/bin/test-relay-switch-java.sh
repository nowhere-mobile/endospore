#!/usr/bin/env bash
# test-relay-switch-java.sh [--mutate] -- owner mode's call-relay gate switch on a SIM's binding form, run under javac
# (NWP-20261216-07).
#
# WHY THIS IS COMMITTED. The call relay (docs/call-relay.md 6.2a, slice R2; docs/product-decisions.md 2026-11-17) puts a
# per-SIM gate switch in owner mode, default on. The daemon half is GET-BINDINGS' "RELAY-OFF <iccid>" lines and
# SET-SIM-RELAY (NWP-20261214-03). RelaySwitch (a pure class, no android import) reads the marks, says whether a SIM's
# switch is on, and maps SET-SIM-RELAY's reply to the switch's state; it is compiled here with BindFormFields (its iccEq)
# and its cases (K1-K7). The SOURCE CHECKS (U1-U5) hold ChooserActivity, on its code with the comments stripped: the two
# approved strings occur exactly once each (U1), the row is added only for a SIM with a binding line (U2), the only
# SET-SIM-RELAY send runs on a started worker thread (U3), its reply goes through RelaySwitch.afterSet, restores the
# switch with the listener detached and shows the screen's failure line (U4), and the binding check and the switch's
# state come from one GET-BINDINGS read (U5), and NWP-20261220-21: the switch is added only when RelaySwitch.flagOff of
# that same read is false, so while NOWHERE_CALL_RELAY is off the form shows no switch (U6). Source checks run first and each failure is printed; the helper's
# absence is reported after them.
#
# NWP-20261230-12 (docs/product-decisions.md 2026-12-13): the OWNER's call-relay switch, Owner settings › This phone ›
# Call relay (beta), on beta images only. The daemon half (GET-RELAY-OWNER answers NA, 0 or 1; SET-RELAY-OWNER answers
# OK, ERR, ERR-NA or DENIED) is phone-RSa's. RelayOwnerSwitch (a second pure helper, no android import) is compiled here
# too: its reply parse (K8), its show rule (K9), its SET request (K10) and its eight words (K11). The source checks on
# ChooserActivity: GET-RELAY-OWNER is sent only inside a started Thread, and the row and its divider become VISIBLE
# only under RelayOwnerSwitch.shown on a still-attached card (U7); the row and its divider are created GONE (U8); the
# SET goes through RelayOwnerSwitch.request on a worker thread, its reply through ReplyCopy.settingSaved, and a refusal
# reverts with the listener detached (U9); the screen's Back sets ownerGroup = OwnerGroups.PHONE (U10); and no word
# of RelayOwnerSwitch is a literal in ChooserActivity, each constant used exactly once (U11).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-relay-switch-java.sh            # the cases + source checks
#   bash test-relay-switch-java.sh --mutate   # ... plus broken copies that must each FAIL on their named check
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
COPY="$root/core/chooser/src/com/nowhere/chooser/RelaySwitch.java"
OWNER="$root/core/chooser/src/com/nowhere/chooser/RelayOwnerSwitch.java"
BFF="$root/core/chooser/src/com/nowhere/chooser/BindFormFields.java"
ACT="$root/core/chooser/src/com/nowhere/chooser/ChooserActivity.java"
CASES="$root/core/chooser/tests/relay-switch/RelaySwitchCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
[ -f "$ACT" ] && [ -f "$BFF" ] && [ -f "$CASES" ] || { echo "FAIL: missing $ACT, $BFF or $CASES" >&2; exit 2; }

JAVAC=""; JAVA=""
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
fi

# body <file> <signature fragment>: from the signature to the first line that is exactly "    }" -- or a marker that
# fails every check when the signature does not occur exactly once (lifted from core/chooser/test-tel-seal.sh).
body(){ [ "$(grep -cF -- "$2" "$1")" = 1 ] || { echo "<signature not exactly once: $2>"; return; }; awk -v sig="$2" -v end="    }" 'index($0, sig) { on = 1 } on { print } on && $0 == end { exit }' "$1"; }
# code: stdin without its comments -- // to the end of a line and /* */ across lines, but not inside a string or char
# literal -- and without the lines that leave blank (lifted from core/chooser/test-tel-seal.sh).
code(){ awk '
{ out = ""; n = length($0); i = 1; str = 0; chr = 0
  while (i <= n) {
    c = substr($0, i, 1); d = substr($0, i, 2)
    if (blk) { if (d == "*/") { blk = 0; i += 2 } else i++; continue }
    if (str || chr) {
      out = out c
      if (c == "\\") { out = out substr($0, i + 1, 1); i += 2; continue }
      if ((str && c == "\"") || (chr && c == "\047")) { str = 0; chr = 0 }
      i++; continue
    }
    if (d == "/*") { blk = 1; i += 2; continue }
    if (d == "//") break
    if (c == "\"") str = 1; else if (c == "\047") chr = 1
    out = out c; i++
  }
  if (out ~ /[^[:space:]]/) print out
}'; }
# cnt <text> <fixed string>: how many lines of <text> hold it. at <text> <fixed string>: the line of its first match,
# or 0. Both on a captured variable, never a pipe into grep -q.
cnt(){ local n; n=$(printf '%s\n' "$1" | grep -cF -- "$2"); echo "${n:-0}"; }
at(){ local n; n=$(printf '%s\n' "$1" | grep -nF -- "$2" | head -1 | cut -d: -f1); echo "${n:-0}"; }

LABEL_LIT='"Answer on my other phones"'
SUB_LIT='"Relay calls to this SIM to your profile'"'"'s other phones"'
READ='final java.util.List<String> lines = bindingReply();'
SUMS='final java.util.List<String[]> sums = bindingSummaries(lines);'
OFF='final java.util.Set<String> relayOff = RelaySwitch.offIccids(lines);'
HAS='if (sums != null && sums != TelArrival.DAMAGED_BINDINGS) for (String[] e : sums) if (e.length >= 5 && iccEq(sim.iccid, e[1])) { hasLine = true; break; }'
BOUND='final boolean bound = hasLine;'
GUARD='if (!bound) return;'
FLAG='final boolean flagOff = RelaySwitch.flagOff(lines);'
FGUARD='if (flagOff) return;'
STATE='final boolean[] relayNow = {RelaySwitch.isOn(sim.iccid, relayOff)};'
AFTER='relayNow[0] = RelaySwitch.afterSet(r, wanted, previous);'
RESTORE='sw.setOnCheckedChangeListener(null); sw.setChecked(relayNow[0]); sw.setOnCheckedChangeListener(self);'
RSHOW='if (!card.isAttachedToWindow() || !RelayOwnerSwitch.shown(st)) return;'
RROW='row = osRow(p, key, RelayOwnerSwitch.ROW, RelayOwnerSwitch.ROW_SUB, v -> setContentView(buildRelayOwnerScreen()));'
RDIV='if (row == relay[0]) { div.setVisibility(View.GONE); relay[1] = div; }'
RSAVE='final boolean saved = ReplyCopy.settingSaved(daemonCmd(RelayOwnerSwitch.request(c)));'
RBACK='ll.addView(ownerBack("Back", v -> { ownerGroup = OwnerGroups.PHONE; setContentView(buildOwnerMenu()); }), new LinearLayout.LayoutParams(MATCH, WRAP));'
# The eight words as Java literals (U11 refuses each in ChooserActivity's code).
RWORDS=(
  '"Call relay (beta)"'
  '"Let your other phones answer calls to this phone'"'"'s SIMs"'
  '"Call relay"'
  '"A beta setting. While it is on, each SIM in Lines & calls › SIM lines gets its own \"Answer on my other phones\" switch."'
  '"Turn on the call relay"'
  '"Off by default. Turning it off stops the relay on this phone."'
  '"This build does not offer the call relay."'
  '"The call relay setting couldn'"'"'t be read right now — open this screen again to retry."'
)
FAILLINE='if (relayNow[0] != wanted) { msg.setTextColor(MUTED); StatusLine.error(msg, BindingMarks.FAILED); }'

# suite <RelaySwitch.java> <ChooserActivity.java> <RelayOwnerSwitch.java> -> 0 pass, 1 a case or source check failed
# (the only code that convicts a mutant), 2 no javac, 3 the class or the cases did not compile.
suite() {
  local copy="$1" act="$2" owner="$3" d out rc bs rd all a b c g og os w k
  local bad=0
  bs=$(body "$act" 'private View buildBindSimScreen(final SimInfo sim0)' | code)
  rd=$(printf '%s\n' "$bs" | awk 'index($0, "final boolean relayOwned = ownerSessionPass != null;") { on = 1 } on { print } on && index($0, "\"nowhere-sim-relay-read\"") { exit }')
  all=$(code < "$act")
  # U1: each approved string occurs exactly once in ChooserActivity's code, and inside the binding form.
  if [ "$(cnt "$all" "$LABEL_LIT")" != 1 ] || [ "$(cnt "$all" "$SUB_LIT")" != 1 ] || [ "$(cnt "$rd" "$LABEL_LIT")" != 1 ] || [ "$(cnt "$rd" "$SUB_LIT")" != 1 ]; then
    echo "  CHECK U1 the two approved strings do not each occur exactly once, in the binding form's relay row" >&2; bad=1; fi
  # U2: the read runs only for a listed SIM, the bound test matches a five-field line by iccEq, and the guard
  # returns before the row is made.
  a=$(at "$bs" 'final boolean relayOwned = ownerSessionPass != null;')
  if [ "$a" -lt 2 ] || [ "$(printf '%s\n' "$bs" | sed -n "$((a - 1))p" | tr -d ' ')" != 'if(!manual){' ] || [ "$(cnt "$rd" "$HAS")" != 1 ] || [ "$(cnt "$rd" "$GUARD")" != 1 ] \
     || { a=$(at "$rd" "$HAS"); b=$(at "$rd" "$BOUND"); g=$(at "$rd" "$GUARD"); c=$(at "$rd" 'final android.widget.Switch relaySw');
          [ "$a" -eq 0 ] || [ "$b" -le "$a" ] || [ "$g" -le "$b" ] || [ "$c" -le "$g" ]; }; then
    echo "  CHECK U2 the relay row is not added only for a SIM with a binding line in the reply" >&2; bad=1; fi
  # U3: the only SET-SIM-RELAY send is the first thing a started worker thread does.
  if [ "$(cnt "$all" 'SET-SIM-RELAY')" != 1 ]; then
    echo "  CHECK U3 SET-SIM-RELAY is not sent from exactly one place in ChooserActivity's code" >&2; bad=1; fi
  perl -0e 'my $m = $ARGV[0]; exit($m =~ /new Thread\(\(\) -> \{\s*final String r = sendDaemon\("SET-SIM-RELAY\\n" \+ sim\.iccid \+ "\\n" \+ \(wanted \? "1" : "0"\) \+ "\\n"\);.*?\}, "nowhere-sim-relay"\)\.start\(\);/s ? 0 : 1)' "$rd" || {
    echo "  CHECK U3 the SET-SIM-RELAY send does not run inside a started new Thread(" >&2; bad=1; }
  # U4: the reply goes through afterSet, the switch is restored with its listener detached, a failure shows the
  # screen's existing failure line, and the state is set before the listener.
  a=$(at "$rd" "$AFTER"); b=$(at "$rd" "$RESTORE"); c=$(at "$rd" "$FAILLINE")
  if [ "$(cnt "$rd" "$AFTER")" != 1 ] || [ "$a" -eq 0 ] || [ "$b" -le "$a" ] || [ "$c" -le "$b" ] \
     || [ "$(cnt "$rd" 'if (!OwnerLanding.lands(owned, ownerSessionPass != null)) return;')" != 1 ] \
     || [ "$(at "$rd" 'relaySw.setChecked(relayNow[0]);')" -eq 0 ] || [ "$(at "$rd" 'relaySw.setOnCheckedChangeListener(')" -le "$(at "$rd" 'relaySw.setChecked(relayNow[0]);')" ]; then
    echo "  CHECK U4 the SET-SIM-RELAY reply does not go through RelaySwitch.afterSet, restore the switch and show the failure line" >&2; bad=1; fi
  # U5: one read gives the bound test and the switch's state, on a started worker thread.
  a=$(at "$rd" "$READ"); b=$(at "$rd" "$SUMS"); c=$(at "$rd" "$OFF")
  if [ "$(cnt "$rd" 'bindingReply()')" != 1 ] || [ "$(cnt "$rd" 'bindingSummaries()')" != 0 ] || [ "$a" -eq 0 ] || [ "$b" -le "$a" ] || [ "$c" -le "$a" ] \
     || [ "$(cnt "$rd" "$STATE")" != 1 ] || [ "$(at "$rd" 'new Thread(() -> {')" -ge "$a" ] || [ "$(cnt "$rd" '}, "nowhere-sim-relay-read").start();')" != 1 ]; then
    echo "  CHECK U5 the bound test and the switch's state do not come from one GET-BINDINGS read on a worker thread" >&2; bad=1; fi
  # U6: the flag comes from U5's read (after it, on the worker thread, before the UI hand-off), and its guard returns
  # before the switch is made.
  a=$(at "$rd" "$READ"); b=$(at "$rd" "$FLAG"); c=$(at "$rd" 'runOnUiThread(() -> {'); g=$(at "$rd" "$FGUARD")
  if [ "$(cnt "$rd" "$FLAG")" != 1 ] || [ "$(cnt "$rd" "$FGUARD")" != 1 ] || [ "$(cnt "$rd" 'flagOff(')" != 1 ] \
     || [ "$a" -eq 0 ] || [ "$b" -le "$a" ] || [ "$c" -le "$b" ] || [ "$g" -le "$c" ] || [ "$(at "$rd" 'final android.widget.Switch relaySw')" -le "$g" ]; then
    echo "  CHECK U6 the switch is not added only when RelaySwitch.flagOff of the one GET-BINDINGS read is false" >&2; bad=1; fi
  # NWP-20261230-12: the owner's switch, in buildOwnerGroup (og) and buildRelayOwnerScreen (os).
  og=$(body "$act" 'private View buildOwnerGroup(String id) {' | code)
  os=$(body "$act" 'private View buildRelayOwnerScreen() {' | code)
  # U7: GET-RELAY-OWNER is sent from exactly two places, each the first thing a started worker thread does, and the
  # row and its divider are set VISIBLE only after the shown guard on an attached card, inside the UI hand-off.
  a=$(at "$og" 'runOnUiThread(() -> {'); b=$(at "$og" "$RSHOW"); c=$(at "$og" 'relay[0].setVisibility(View.VISIBLE);'); g=$(at "$og" 'if (relay[1] != null) relay[1].setVisibility(View.VISIBLE);')
  if [ "$(cnt "$all" 'GET-RELAY-OWNER')" != 2 ] || [ "$(cnt "$og" 'GET-RELAY-OWNER')" != 1 ] || [ "$(cnt "$os" 'GET-RELAY-OWNER')" != 1 ] \
     || [ "$(cnt "$og" "$RSHOW")" != 1 ] || [ "$(cnt "$og" 'setVisibility(View.VISIBLE)')" != 2 ] \
     || [ "$a" -eq 0 ] || [ "$b" -le "$a" ] || [ "$c" -le "$b" ] || [ "$g" -le "$c" ]; then
    echo "  CHECK U7 the relay row is not shown only under RelayOwnerSwitch.shown of a GET-RELAY-OWNER read" >&2; bad=1; fi
  perl -0e 'my $m = $ARGV[0]; exit($m =~ /new Thread\(\(\) -> \{\s*final RelayOwnerSwitch\.State st = RelayOwnerSwitch\.state\(daemonCmd\("GET-RELAY-OWNER"\)\);.*?\}, "nowhere-relay-owner-row"\)\.start\(\);/s ? 0 : 1)' "$og" \
    && perl -0e 'my $m = $ARGV[0]; exit($m =~ /new Thread\(\(\) -> \{\s*final RelayOwnerSwitch\.State st = RelayOwnerSwitch\.state\(daemonCmd\("GET-RELAY-OWNER"\)\);.*?\}, "nowhere-relay-owner-read"\)\.start\(\);/s ? 0 : 1)' "$os" || {
    echo "  CHECK U7 a GET-RELAY-OWNER read does not run inside a started new Thread(" >&2; bad=1; }
  # U8: the relay row is created GONE, the line after it is made, and the divider before it is created GONE before
  # it is added to the card.
  a=$(at "$og" "$RROW"); b=$(at "$og" "$RDIV"); c=$(at "$og" 'card.addView(div, new LinearLayout.LayoutParams(MATCH, dp(1)));')
  if [ "$(cnt "$og" "$RROW")" != 1 ] || [ "$a" -eq 0 ] || [ "$(printf '%s\n' "$og" | sed -n "$((a + 1))p" | sed 's/^ *//')" != 'row.setVisibility(View.GONE);' ] \
     || [ "$(cnt "$og" "$RDIV")" != 1 ] || [ "$b" -eq 0 ] || [ "$c" -le "$b" ]; then
    echo "  CHECK U8 the relay row and its divider are not created GONE" >&2; bad=1; fi
  # U9: the only SET-RELAY-OWNER is RelayOwnerSwitch.request, sent first thing on a started worker thread; its reply
  # goes through ReplyCopy.settingSaved, and a refusal restores the switch with its listener detached. The state is
  # set before the listener.
  a=$(at "$os" "$RSAVE"); b=$(at "$os" 'relaySw.setOnCheckedChangeListener(null);'); c=$(at "$os" 'relaySw.setChecked(!c);'); g=$(at "$os" 'relaySw.setOnCheckedChangeListener(self);')
  if [ "$(cnt "$all" 'SET-RELAY-OWNER')" != 0 ] || [ "$(cnt "$all" 'RelayOwnerSwitch.request(')" != 1 ] || [ "$(cnt "$os" "$RSAVE")" != 1 ] \
     || [ "$a" -eq 0 ] || [ "$(at "$os" 'if (saved) { relayMsg.setVisibility(View.GONE); return; }')" -le "$a" ] \
     || [ "$b" -le "$(at "$os" 'if (saved) { relayMsg.setVisibility(View.GONE); return; }')" ] || [ "$c" -ne $((b + 1)) ] || [ "$g" -ne $((c + 1)) ] \
     || [ "$(at "$os" 'relaySw.setChecked(st == RelayOwnerSwitch.State.ON);')" -eq 0 ] \
     || [ "$(at "$os" 'relaySw.setOnCheckedChangeListener(new')" -le "$(at "$os" 'relaySw.setChecked(st == RelayOwnerSwitch.State.ON);')" ]; then
    echo "  CHECK U9 the SET-RELAY-OWNER reply does not go through ReplyCopy.settingSaved and revert with the listener detached" >&2; bad=1; fi
  perl -0e 'my $m = $ARGV[0]; exit($m =~ /new Thread\(\(\) -> \{\s*final boolean saved = ReplyCopy\.settingSaved\(daemonCmd\(RelayOwnerSwitch\.request\(c\)\)\);.*?\}, "nowhere-relay-owner-set"\)\.start\(\);/s ? 0 : 1)' "$os" || {
    echo "  CHECK U9 the SET-RELAY-OWNER send does not run inside a started new Thread(" >&2; bad=1; }
  # U10: the screen's one Back returns to This phone.
  if [ "$(cnt "$os" "$RBACK")" != 1 ] || [ "$(cnt "$os" 'ownerBack(')" != 1 ]; then
    echo "  CHECK U10 the call relay screen's Back does not set ownerGroup = OwnerGroups.PHONE" >&2; bad=1; fi
  # U11: no word of RelayOwnerSwitch is a literal in ChooserActivity's code, and each constant is used exactly once.
  for w in "${RWORDS[@]}"; do
    if [ "$(cnt "$all" "$w")" != 0 ]; then echo "  CHECK U11 ChooserActivity holds the literal $w" >&2; bad=1; fi
  done
  for k in ROW ROW_SUB TITLE INTRO SWITCH NOTE NOT_HERE_LINE READ_FAILED; do
    if [ "$(printf '%s\n' "$all" | K="$k" perl -ne '$n += () = /RelayOwnerSwitch\.\Q$ENV{K}\E(?![A-Za-z0-9_])/g; END { print $n + 0 }')" != 1 ]; then
      echo "  CHECK U11 RelayOwnerSwitch.$k is not used exactly once in ChooserActivity" >&2; bad=1; fi
  done
  # F0: the helpers themselves -- missing (origin/main) is reported AFTER the source checks, so all failures show.
  [ -f "$copy" ] || { echo "  FAIL  RelaySwitch.java does not exist" >&2; return 1; }
  [ -f "$owner" ] || { echo "  FAIL  RelayOwnerSwitch.java does not exist" >&2; return 1; }
  if grep -q 'android\.' "$copy"; then echo "  FAIL  RelaySwitch.java mentions android. -- it must stay java.* only" >&2; bad=1; fi
  if grep -q 'android\.' "$owner"; then echo "  FAIL  RelayOwnerSwitch.java mentions android. -- it must stay java.* only" >&2; bad=1; fi
  [ "$bad" -eq 0 ] || return 1
  if [ -z "$JAVAC" ]; then
    echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip: install a JDK or run it on the build VM." >&2
    return 2
  fi
  d=$(mktemp -d -p "$W")
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$copy" "$d/src/com/nowhere/chooser/RelaySwitch.java"
  cp "$owner" "$d/src/com/nowhere/chooser/RelayOwnerSwitch.java"
  cp "$BFF" "$d/src/com/nowhere/chooser/BindFormFields.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/RelaySwitchCases.java"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then return 3; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.RelaySwitchCases 2>&1); rc=$?
  echo "$out"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

[ -z "$JAVAC" ] || "$JAVAC" -J-Djava.io.tmpdir="$W" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
echo "== $COPY"
suite "$COPY" "$ACT" "$OWNER"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED (rc=$rc)"; exit "$rc"; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named check -- a mutant that does not apply or compile proves nothing)"
mut() { # mut <label> <convicting check, or "pass" for a control> <copy|act|owner> <perl-expr>
  local md mc ma mo mrc mout mtarget; md=$(mktemp -d -p "$W"); mc="$md/RelaySwitch.java"; ma="$md/ChooserActivity.java"
  mo="$md/RelayOwnerSwitch.java"
  cp "$COPY" "$mc"; cp "$ACT" "$ma"; cp "$OWNER" "$mo"
  case "$3" in
    copy) mtarget="$mc" ;;
    act) mtarget="$ma" ;;
    owner) mtarget="$mo" ;;
    *) echo "  ERROR     $1 -- unknown target $3"; return 1 ;;
  esac
  if ! perl -0pi -e "$4" "$mtarget"; then echo "  ERROR     $1 -- perl failed on the mutation"; return 1; fi
  if cmp -s "$COPY" "$mc" && cmp -s "$ACT" "$ma" && cmp -s "$OWNER" "$mo"; then echo "  INERT     $1 -- the mutation changed nothing"; return 1; fi
  mout=$(suite "$mc" "$ma" "$mo" 2>&1); mrc=$?
  if [ "$2" = pass ]; then
    [ "$mrc" -eq 0 ] && { echo "  passes    $1 (control)"; return 0; }
    echo "  BROKEN    $1 -- the control failed (rc=$mrc)"; printf '%s\n' "$mout" | grep -E 'FAIL|CHECK' | head -5; return 1
  fi
  case "$mrc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) case "$mout" in
         *"$2"*) echo "  convicted $1 (by $2)"; return 0 ;;
         *) echo "  WRONG     $1 -- failed, but not on $2"; printf '%s\n' "$mout" | grep -E 'FAIL|CHECK' | head -5; return 1 ;;
       esac ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile or run (rc=$mrc)"; return 1 ;;
  esac
}
fails=0
mut "M1 isOn's default is off"            "--- FAIL K1 no RELAY-OFF line, bound SIM is on" copy 's/(if \(BindFormFields\.iccEq\(iccid, m\)\) return )false;\n(\s*)return true;/${1}true;\n${2}return false;/' || fails=$((fails+1))
mut "M2 afterSet never reverts"           "--- FAIL K6 \"NOTFOUND\" keeps it off"          copy 's/\? wanted : previous;/? wanted : wanted;/' || fails=$((fails+1))
mut "M3 isOn matches without iccEq"       "--- FAIL K3 filler on the mark is off"          copy 's/BindFormFields\.iccEq\(iccid, m\)/m.equals(iccid)/' || fails=$((fails+1))
mut "M4 the bound-only guard is removed"  "CHECK U2"                                       act  's/\n[ ]*if \(!bound\) return;[^\n]*//' || fails=$((fails+1))
mut "M5 flagOff is true on BUSY"          "--- FAIL K7 BUSY with the line is not off"      copy 's/!lines\.get\(0\)\.trim\(\)\.equals\("OK"\)\) return false;/!lines.get(0).trim().equals("OK") \&\& !lines.get(0).trim().equals("BUSY")) return false;/' || fails=$((fails+1))
mut "M6 the flag guard is removed"        "CHECK U6"                                       act  's/\n[ ]*if \(flagOff\) return;[^\n]*//' || fails=$((fails+1))
mut "M7 a second GET-BINDINGS read for the flag" "CHECK U5"                                act  's/RelaySwitch\.flagOff\(lines\)/RelaySwitch.flagOff(bindingReply())/' || fails=$((fails+1))
mut "M8 NA parsed as OFF"                 "--- FAIL K8 \"NA\" is NOT_HERE"                 owner 's/if \(t\.equals\("NA"\)\) return State\.NOT_HERE;/if (t.equals("NA")) return State.OFF;/' || fails=$((fails+1))
mut "M9 shown(UNKNOWN) is true"           "--- FAIL K9 UNKNOWN is not shown"               owner 's/return s == State\.ON \|\| s == State\.OFF;/return s == State.ON || s == State.OFF || s == State.UNKNOWN;/' || fails=$((fails+1))
mut "M10 the request is inverted"         "--- FAIL K10 request(true)"                     owner 's/\(on \? "1" : "0"\)/(on ? "0" : "1")/' || fails=$((fails+1))
mut "M11 the row's GONE start is removed" "CHECK U8"                                       act   's/(RelayOwnerSwitch\.ROW_SUB, v -> setContentView\(buildRelayOwnerScreen\(\)\)\);)\n[ ]*row\.setVisibility\(View\.GONE\);/$1/' || fails=$((fails+1))
mut "M12 the row's read is off the thread" "CHECK U7"                                      act   's/new Thread\(\(\) -> \{\n(\s*)final RelayOwnerSwitch\.State st = RelayOwnerSwitch\.state\(daemonCmd\("GET-RELAY-OWNER"\)\);(\n\s*runOnUiThread\(\(\) -> \{\n\s*if \(!card)/final RelayOwnerSwitch.State st = RelayOwnerSwitch.state(daemonCmd("GET-RELAY-OWNER"));\n$1new Thread(() -> {$2/' || fails=$((fails+1))
mut "M13 the save's revert is removed"    "CHECK U9"                                       act   's/\n[ ]*relaySw\.setOnCheckedChangeListener\(null\);[^\n]*\n[ ]*relaySw\.setChecked\(!c\);\n[ ]*relaySw\.setOnCheckedChangeListener\(self\);//' || fails=$((fails+1))
mut "M14 the screen's Back opens the home" "CHECK U10"                                     act   's/ownerGroup = OwnerGroups\.PHONE; setContentView/ownerGroup = null; setContentView/' || fails=$((fails+1))
mut "C1 a comment edit (control)"         pass                                             act   's/(    private View buildRelayOwnerScreen\(\) \{\n)/$1        \/\/ a comment the suite must not see\n/' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
