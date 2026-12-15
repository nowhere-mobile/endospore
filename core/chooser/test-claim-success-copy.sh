#!/usr/bin/env bash
# test-claim-success-copy.sh [--mutate] -- what the claim screen says after CLAIM OK (NWP-20261014-33).
#
# A claim only FUNDS the wallet; the plan starts after the activation-jitter window (billing.go ActivateAfter),
# up to two days later. The screen used to say "Your storage plan is active" at once, identically for a first
# purchase and an extension, while Storage said "Purchased -- starting shortly". ProfileActivity.claimDoneText is
# the pure member that now picks the line from the GET-BILLING reply. It is EXTRACTED verbatim (brace-matched)
# from the shipped source and RUN under a real JVM; the two retired literals are grep-asserted absent.
#
# NWP-20261227-05 (backlog row "P1: every user-facing daemon read/write that times out fails SILENTLY, and the
# silence is indistinguishable from a real answer", §B): after the claim the screen sends BACKUP to roam the new
# credit at once. That send dropped its reply, so a BUSY (a save in flight, or the session lock held) lost the save
# unseen. ProfileActivity.backupUntilTaken asks again while the reply is null, empty or starts with BUSY (a BUSY
# save-in-flight joined a save that may predate the credit), up to 3 asks 10 s apart. It is EXTRACTED and RUN too,
# and the pins hold addCreditsScreen to it: 3 asks, 10_000 ms, no bare BACKUP send, doneText shown first, and a log
# line that classes the reply's first word and never prints the reply.
#
# NWP-20261214-09 (docs/product-decisions.md, 2026-12-14, "a bigger plan starts at once"): when the GET-BILLING read
# after the claim says upgrade=1, that save starts the bigger plan. The screen shows "starting your bigger plan" with
# the spinner, and once the save answers it reads GET-BILLING again and says the plan is on, or, still waiting, that it
# starts at the next save. claimUpgradeWaiting and claimUpgradeText are EXTRACTED and RUN; the pins hold the order.
# Needs a JDK and FAILS (exit 2) without one: javac/java from PATH, then the build VM's prebuilt JDK 21.
#
#   bash test-claim-success-copy.sh            # the truth table, byte-pinned
#   bash test-claim-success-copy.sh --mutate   # ... plus mutants that must each be CONVICTED
set -uo pipefail

PROFILE="$(cd "$(dirname "$0")" && pwd)/src/com/nowhere/chooser/ProfileActivity.java"
MUTATE=0
for a in "$@"; do
  case "$a" in
    --mutate) MUTATE=1 ;;
    *) echo "usage: $0 [--mutate]" >&2; exit 2 ;;
  esac
done

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-claim-success-copy: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

extract() { # extract <file> <signature-fragment> -- the member, brace-matched
  python3 - "$1" "$2" <<'PY'
import io, sys
src = io.open(sys.argv[1], encoding='utf-8').read()
i = src.find(sys.argv[2])
if i < 0:
    sys.stderr.write('NOT FOUND: ' + sys.argv[2] + '\n'); sys.exit(1)
j = src.index('{', i); depth = 0
for k in range(j, len(src)):
    if src[k] == '{': depth += 1
    elif src[k] == '}':
        depth -= 1
        if depth == 0:
            print(src[i:k+1]); sys.exit(0)
sys.stderr.write('UNBALANCED\n'); sys.exit(1)
PY
}

suite() { # suite <ProfileActivity.java> [quiet] -> 0 pass, 1 fail, 3 extraction failed, 4 compile failed
  rm -f "$WORK/ClaimCopy.java" "$WORK"/*.class
  local body
  body=$(extract "$1" 'static String claimDoneText(String billingReply)') || { [ "${2:-}" = quiet ] || echo "EXTRACTION FAILED"; return 3; }
  local bu uw ut us
  bu=$(extract "$1" 'static String backupUntilTaken(') || { [ "${2:-}" = quiet ] || echo "EXTRACTION FAILED: backupUntilTaken"; return 3; }
  uw=$(extract "$1" 'static boolean claimUpgradeWaiting(String billingReply)') || { [ "${2:-}" = quiet ] || echo "EXTRACTION FAILED: claimUpgradeWaiting"; return 3; }
  ut=$(extract "$1" 'static String claimUpgradeText(String billingReply)') || { [ "${2:-}" = quiet ] || echo "EXTRACTION FAILED: claimUpgradeText"; return 3; }
  us=$(grep -m1 'static final String CLAIM_UPGRADE_STARTING = ' "$1") || { [ "${2:-}" = quiet ] || echo "EXTRACTION FAILED: CLAIM_UPGRADE_STARTING"; return 3; }
  {
    echo 'final class Lifted {'
    echo "$body"
    echo "$bu"
    echo "$uw"
    echo "$ut"
    echo "$us"
    echo '}'
    cat <<'JAVA'
public class ClaimCopy {
  static int fails = 0;
  static void eq(String what, String got, String want) {
    if (want.equals(got)) System.out.println("  PASS  " + what);
    else { System.out.println("  FAIL  " + what + ": got \"" + got + "\", want \"" + want + "\""); fails++; }
  }
  // NWP-20261227-05: backupUntilTaken with a scripted daemon (replies in order) and a recorded sleep.
  static void bu(String what, String[] replies, int attempts, String want, int wantAsks, String wantSleeps) {
    final int[] asks = { 0 };
    final StringBuilder sleeps = new StringBuilder();
    String got = Lifted.backupUntilTaken(() -> {
      String r = asks[0] < replies.length ? replies[asks[0]] : "OK";
      asks[0]++;
      return r;
    }, attempts, ms -> sleeps.append(sleeps.length() == 0 ? "" : ",").append(ms), 10000);
    boolean ok = (want == null ? got == null : want.equals(got)) && asks[0] == wantAsks && wantSleeps.equals(sleeps.toString());
    if (ok) System.out.println("  PASS  backupUntilTaken " + what);
    else {
      System.out.println("  FAIL  backupUntilTaken " + what + ": got " + got + " after " + asks[0] + " ask(s), sleeps ["
          + sleeps + "]; want " + want + ", " + wantAsks + ", [" + wantSleeps + "]");
      fails++;
    }
  }
  public static void main(String[] a) {
    final String PENDING = "Code redeemed — your plan starts shortly. Its term is measured from when it starts.";
    final String EXTEND = "Code redeemed — your plan will be extended shortly; Storage shows the new end date once it applies.";
    final String PLAIN = "Code redeemed.";
    long far = System.currentTimeMillis() / 1000L / 604800L + 1000;
    eq("pending, never leased", Lifted.claimDoneText("OK credit=10 through=0 pending=1 plangb=10 periods=3"), PENDING);
    eq("pending, through absent", Lifted.claimDoneText("OK credit=10 pending=1"), PENDING);
    eq("pending on a live term", Lifted.claimDoneText("OK credit=10 through=" + far + " pending=1 epochsec=604800"), EXTEND);
    eq("pending on an expired term is not 'extended'", Lifted.claimDoneText("OK credit=10 through=5 pending=1"), PLAIN);
    eq("live term, nothing pending", Lifted.claimDoneText("OK credit=10 through=" + far), PLAIN);
    eq("balance below plan cost (no pending=)", Lifted.claimDoneText("OK credit=2 through=0"), PLAIN);
    eq("NONE", Lifted.claimDoneText("NONE"), PLAIN);
    eq("ERR", Lifted.claimDoneText("ERR timeout"), PLAIN);
    eq("null", Lifted.claimDoneText(null), PLAIN);
    eq("empty", Lifted.claimDoneText(""), PLAIN);
    eq("garbage", Lifted.claimDoneText("\u0000 pending=1 ???"), PLAIN);
    eq("non-numeric pending", Lifted.claimDoneText("OK through=0 pending=x"), PLAIN);
    for (String s : new String[] { PENDING, EXTEND, PLAIN }) {
      String l = s.toLowerCase();
      if (l.contains("active") || l.contains("credit") || l.contains("token") || l.contains("jitter")) {
        System.out.println("  FAIL  forbidden word in: " + s); fails++;
      }
    }
    // NWP-20261214-09: the bigger plan's lines.
    final String STARTING = "Code redeemed — starting your bigger plan…";
    final String ON = "Code redeemed — your bigger plan is on. Storage shows its size and end date.";
    final String NEXT = "Code redeemed — your bigger plan starts at the next save, within a few minutes.";
    eq("the starting line", Lifted.CLAIM_UPGRADE_STARTING, STARTING);
    eq("upgrade=1 is waiting", String.valueOf(Lifted.claimUpgradeWaiting("OK credit=300 through=" + far + " pending=1 upgrade=1")), "true");
    eq("pending=1 alone is not an upgrade", String.valueOf(Lifted.claimUpgradeWaiting("OK credit=30 through=" + far + " pending=1")), "false");
    eq("upgrade=0 is not an upgrade", String.valueOf(Lifted.claimUpgradeWaiting("OK pending=1 upgrade=0")), "false");
    eq("upgrade=1x is not an upgrade", String.valueOf(Lifted.claimUpgradeWaiting("OK pending=1 upgrade=1x")), "false");
    eq("a non-OK reply is not an upgrade", String.valueOf(Lifted.claimUpgradeWaiting("ERR upgrade=1")), "false");
    eq("null is not an upgrade", String.valueOf(Lifted.claimUpgradeWaiting(null)), "false");
    eq("after the save, started", Lifted.claimUpgradeText("OK credit=0 through=" + far + " plangb=100"), ON);
    eq("after the save, still waiting", Lifted.claimUpgradeText("OK credit=300 through=" + far + " pending=1 upgrade=1"), NEXT);
    eq("after the save, no answer", Lifted.claimUpgradeText(null), PLAIN);
    eq("after the save, ERR", Lifted.claimUpgradeText("ERR timeout"), PLAIN);
    bu("OK at once", new String[] { "OK" }, 3, "OK", 1, "");
    bu("BUSY, BUSY seal-in-flight, OK", new String[] { "BUSY", "BUSY seal-in-flight", "OK" }, 3, "OK", 3, "10000,10000");
    bu("null, empty, BUSY", new String[] { null, "", "BUSY" }, 3, "BUSY", 3, "10000,10000");
    bu("ERR-x taken at once", new String[] { "ERR-x" }, 3, "ERR-x", 1, "");
    bu("whitespace is no answer", new String[] { "  ", "OK" }, 3, "OK", 2, "10000");
    bu("never more than attempts", new String[] { "BUSY", "BUSY", "BUSY", "OK" }, 3, "BUSY", 3, "10000,10000");
    bu("attempts 0 asks nothing", new String[] { "OK" }, 0, null, 0, "");
    System.out.println(fails == 0 ? "suite passed" : "suite FAILED (" + fails + ")");
    System.exit(fails == 0 ? 0 : 1);
  }
}
JAVA
  } > "$WORK/ClaimCopy.java"
  "$JAVAC" -nowarn -d "$WORK" "$WORK/ClaimCopy.java" 2>"$WORK/javac.err" || { [ "${2:-}" = quiet ] || head -5 "$WORK/javac.err"; return 4; }
  if [ "${2:-}" = quiet ]; then "$JAVA" -Djava.io.tmpdir="$WORK" -cp "$WORK" ClaimCopy >/dev/null 2>&1
  else "$JAVA" -Djava.io.tmpdir="$WORK" -cp "$WORK" ClaimCopy; fi
}

# NWP-20261227-05: addCreditsScreen saves the credit through backupUntilTaken. Comments are dropped and whitespace
# runs folded first. pins <file> [quiet] -> 0 pass, 1 fail.
pins() {
  python3 - "$1" "${2:-}" <<'PINS'
import io, re, sys
src = io.open(sys.argv[1], encoding='utf-8').read()
quiet = sys.argv[2] == 'quiet'
def strip(s):
    out = []; i = 0; n = len(s)
    while i < n:
        if s.startswith('//', i):
            while i < n and s[i] != '\n': i += 1
        elif s.startswith('/*', i):
            j = s.find('*/', i + 2); i = n if j < 0 else j + 2
        elif s[i] in '"\'':
            q = s[i]; j = i + 1
            while j < n and s[j] != q: j += 2 if s[j] == '\\' else 1
            out.append(s[i:j + 1]); i = j + 1
        else:
            out.append(s[i]); i += 1
    return ''.join(out)
code = strip(src)
body = ''
i = code.find('private void addCreditsScreen(')
if i >= 0:
    j = code.index('{', i); d = 0
    for k in range(j, len(code)):
        if code[k] == '{': d += 1
        elif code[k] == '}':
            d -= 1
            if d == 0: body = code[j:k + 1]; break
nb = re.sub(r'\s+', ' ', body)
fails = 0
def ok(what, cond):
    global fails
    if not quiet: print(('  PASS  ' if cond else '  FAIL  ') + what)
    if not cond: fails += 1
ok('control: addCreditsScreen is found', body != '')
call = 'backupUntilTaken(() -> sendDaemon("BACKUP\\n"), 3, '
pause = 'ms -> { try { Thread.sleep(ms); } catch (InterruptedException e) { Thread.currentThread().interrupt(); } }, 10_000);'
ok('addCreditsScreen saves the credit through backupUntilTaken: 3 asks, 10_000 ms apart, the interrupt kept',
   nb.count(call + pause) == 1)
ok('addCreditsScreen holds no bare sendDaemon("BACKUP\\n");', 'sendDaemon("BACKUP\\n");' not in nb)
ok('BACKUP is sent only through backupUntilTaken', nb.count('"BACKUP\\n"') == 1)
d = nb.find('msg.setText(doneText);'); b = nb.find(call)
ok('doneText is shown before the save is asked', 0 <= d < b)
log = ('Log.i("NowhereChooser", "claim backup: " + (first.isEmpty() ? "none" : "OK".equals(first) || "BUSY".equals(first)'
       ' ? first : "other") + " after the last ask (NWP-20261227-05)");')
ok('the log line classes the last reply as OK, BUSY, none or other, after the asks', nb.count(log) == 1 and b < nb.find(log))
# NWP-20261214-09: the bigger plan's screen.
ok('the upgrade is read from the first GET-BILLING, and that read feeds claimDoneText otherwise',
   'final String billing = sendDaemon("GET-BILLING\\n"); final boolean upgrade = claimUpgradeWaiting(billing); '
   'final String doneText = upgrade ? CLAIM_UPGRADE_STARTING : claimDoneText(billing);' in nb)
ok('an upgrade shows the starting line with the spinner', 'if (upgrade) StatusLine.busy(msg, doneText); else msg.setText(doneText);' in nb)
after = 'if (upgrade) { final String after = claimUpgradeText(sendDaemon("GET-BILLING\\n"));'
ok('after the save answers, an upgrade reads GET-BILLING again and shows claimUpgradeText', nb.count(after) == 1
   and nb.find(log) < nb.find(after) and 'runOnUiThread(() -> { msg.setTextColor(ACCENT); msg.setText(after); });' in nb)
ok('first is the first word of the last reply', 'final String first = saved == null || saved.trim().isEmpty() ? "" : saved.trim().split("\\\\s+")[0];' in nb)
sys.exit(1 if fails else 0)
PINS
}

# The handler must not carry the retired literals.
gone() { # gone <file> -> 0 when neither retired literal is present
  local hits
  hits=$(grep -nF -e 'Your storage plan is active' -e 'Your plan is active, but' "$1" || true)
  [ -z "$hits" ] || { echo "$hits"; return 1; }
}

suite "$PROFILE"; RC=$?
[ "$RC" -ge 3 ] && exit 2
pins "$PROFILE" || RC=1
if gone "$PROFILE"; then echo "  PASS  no retired 'is active' literal in ProfileActivity"
else echo "  FAIL  retired literal present"; RC=1; fi
[ "$MUTATE" = 0 ] && exit $RC
[ "$RC" = 0 ] || { echo; echo "suite already failing -- fix that before mutating"; exit $RC; }

echo
echo "== mutations (each MUST be convicted) =="
MRC=0
mutant() { # mutant <label> <sed script> [literal: restore a retired literal | pin: the addCreditsScreen pins]
  local m="$WORK/mut.java" rc=0
  sed "$2" "$PROFILE" > "$m"
  if cmp -s "$PROFILE" "$m"; then printf '  ⚠ NOT APPLIED %s\n' "$1"; MRC=1; return; fi
  if [ "${3:-}" = literal ]; then
    gone "$m" >/dev/null && rc=0 || rc=1
  elif [ "${3:-}" = pin ]; then
    pins "$m" quiet && rc=0 || rc=1
  else
    suite "$m" quiet; rc=$?
  fi
  case "$rc" in
    0) printf '  ⚠ SURVIVED  %s\n' "$1"; MRC=1 ;;
    1) printf '  convicted   %s\n' "$1" ;;
    *) printf '  ⚠ DID NOT BUILD %s\n' "$1"; MRC=1 ;;
  esac
}
CD='/static String claimDoneText(/,/^    }/'
mutant "M1 the old 'storage plan is active' line restored" 's/"Your code is redeemed, but saving/"Your plan is active, but saving/' literal
mutant "M2 the old success line restored"  "$CD s/\"Code redeemed\\.\"/\"Your storage plan is active — it's ready to use.\"/" literal
mutant "M3 pending claim says extended"    "$CD s/pending > 0 \&\& through <= 0/pending > 0 \&\& through < 0/"
mutant "M4 extension branch dropped"       "$CD s/through >= System.currentTimeMillis/through < System.currentTimeMillis/"
mutant "M5 pending ignored"                "$CD s/long through = -1, epochsec = 604800, pending = 0;/long through = -1, epochsec = 604800, pending = 0; if (true) return \"Code redeemed.\";/"
mutant "M6 pending wording explains jitter" "$CD s/Its term is measured from when it starts\\./Its term is measured from when it starts (jitter window)./"
# NWP-20261227-05: the claim's credit save.
BU='/static String backupUntilTaken(/,/^    }/'
mutant "C1 a sleep after the last ask"    "$BU { s/if (i > 0) sleep\.accept(gapMs);//; s/reply = ask\.get();/reply = ask.get(); sleep.accept(gapMs);/; }"
mutant "C2 BUSY seal-in-flight taken"     "$BU s/!reply\.trim()\.startsWith(\"BUSY\")/!reply.trim().equals(\"BUSY\")/"
mutant "C3 an empty reply taken"          "$BU s/reply != null \&\& !reply\.trim()\.isEmpty() \&\& /reply != null \&\& /"
mutant "C4 the bare BACKUP send restored" 's/^\( *\)final String saved = backupUntilTaken(/\1sendDaemon("BACKUP\\n");\n\1final String saved = backupUntilTaken(/' pin
# NWP-20261214-09: the bigger plan's screen.
UW='/static boolean claimUpgradeWaiting(/,/^    }/'
UT='/static String claimUpgradeText(/,/^    }/'
mutant "U1 pending=1 read as an upgrade"      "$UW s/tok.equals(\"upgrade=1\")/tok.startsWith(\"upgrade=\") || tok.equals(\"pending=1\")/"
mutant "U2 a non-OK reply read as an upgrade" "$UW s/!billingReply.trim().startsWith(\"OK\")/false/"
mutant "U3 still waiting said to be on"       "$UT s/if (claimUpgradeWaiting(billingReply))/if (false)/"
mutant "U4 the starting line says it is on"   's/2014 starting your bigger plan.u2026"/2014 your bigger plan is on"/'
mutant "U5 the read after the save dropped"   's/final String after = claimUpgradeText(sendDaemon("GET-BILLING\\n"));/final String after = CLAIM_UPGRADE_STARTING;/' pin
mutant "U6 no spinner while it starts"        's/if (upgrade) StatusLine.busy(msg, doneText); else msg.setText(doneText);/msg.setText(doneText);/' pin
echo
[ "$MRC" = 0 ] && echo "all mutations convicted" || echo "⚠ at least one mutation was not convicted"
exit $MRC
