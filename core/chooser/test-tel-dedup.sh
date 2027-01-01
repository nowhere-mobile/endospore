#!/usr/bin/env bash
# test-tel-dedup.sh [<chooser src dir>] [--mutate] -- a resent text is found in Messages, not shown twice
# (NWP-20261006-07).
#
# WHY THIS IS COMMITTED. Since NWP-20261006-05 a delivered row keeps its sealed copy until the chooser acknowledges
# inserting it, and an unacknowledged copy is delivered again at the profile's next sign-in. A text inserted whose
# acknowledgement was lost therefore comes back. Calls were always safe (the call log reads back), but the chooser
# could not read its own Messages (READ_SMS was ceded to the default SMS app), so the text showed twice. The fix is
# three small pieces, any of which a later edit can drop without breaking a build: the READ_SMS grant at the start of
# a delivery run, the SMS existence check before the insert, and the MMS message id that names a delivery (an MMS
# date is in seconds, too coarse to find one message). The chooser has no unit-test harness, so these are
# source-level checks: the new methods are PINNED BYTE FOR BYTE, comments included, and the call sites are checked
# by line and order.
#
# NWP-20261112-21: a lookup that did not complete is UNKNOWN, never "absent". exists() and mmsExists() answered false
# for a null cursor and for any throw, so a query that failed while the providers churn at sign-in read as "no such
# row": a call inserted on pass 1 was inserted again on pass 2, and a text redelivered after a lost acknowledgement was
# inserted again when its first lookup threw. They now answer TRUE, FALSE or null; rowStep() maps null to RETRY, so
# deliver()/deliverMms() insert nothing on it, and a call is acknowledged only on a completed lookup that found it.
# The post-insert read-back goes through readBack(), which counts an unknown answer like every other lookup site and
# accepts only TRUE. rowStep and readBack are lifted and RUN under javac, so this suite needs a JDK and FAILS (exit 2) without one -- a suite that
# skips would read green on a runner that never ran it. javac/java come from PATH, then the build VM's prebuilt JDK 21.
#
# NWP-20261129-02: run() reads each inserted row back after the last pass, as evidence only. Those two calls hand their
# Boolean to TelSeen.readBack and never unbox it, behind `canRead ?` (test-tel-seen-java.sh pins them).
#
# NWP-20261224-03 (convergence slice 4, docs/multi-device-convergence.md 6.2, 6.3): a text is found by its K2 fields
# (type, address, date, date_sent, body), not its millisecond alone, so two texts in one millisecond are both kept, and
# an MMS by its message id and inbox box. SMS_K2_WHERE, smsK2Args, smsK2Key and mmsK2Key are lifted and RUN under javac
# (K1-K3); smsExists and mmsExists are pinned byte for byte; PIN K2-same holds every SMS look-up and key in deliver() to
# the very `from` and `body` the insert writes, so the look-up asks for what the provider was given.
#
# NWP-20261226-06 (slice 4, docs/multi-device-convergence.md 6.3): a call is found by its K2 fields (number, date,
# duration, type), not its millisecond alone, so two calls in one millisecond are two rows. CALL_K2_WHERE and callK2Args
# are lifted and RUN under javac (K4); callExists is pinned byte for byte; PIN K2-call holds deliver()'s look-up and
# read-back to the very number, date, duration and type the insert writes, and ackLanded and run()'s re-stage check to
# the row's f[1]..f[4]. exists() is left for the SMS evidence read-back only.
#
#   bash test-tel-dedup.sh            # the invariants
#   bash test-tel-dedup.sh --mutate   # ... plus mutations that must each CONVICT the suite
#
# Exit: 0 pass, 1 a check failed, 2 setup (no file, no JDK, no perl).
set -uo pipefail

MUTATE=no; SRC=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SRC="$a" ;; esac; done
SRC="${SRC:-$(dirname "$0")/src/com/nowhere/chooser}"
TI="$SRC/TelIngest.java"
[ -f "$TI" ] || { echo "no such file: $TI" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-tel-dedup: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v perl >/dev/null 2>&1 || { echo "test-tel-dedup: FAIL -- no perl; this suite did NOT run" >&2; exit 2; }

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# body <file> <signature fragment>: the method's lines, from its signature to the first line closing it at the class's
# method indent ("    }"), or the signature line alone for a one-line method -- or a marker that fails every pin
# when the signature does not occur exactly once.
body(){
  [ "$(grep -cF -- "$2" "$1")" = 1 ] || { echo "<signature not exactly once: $2>"; return; }
  awk -v sig="$2" 'index($0, sig) { on = 1; print; if ($0 ~ /}$/) exit; next } on { print } on && /^    }$/ { exit }' "$1"
}
pin(){ if [ "$2" = "$3" ]; then ok "$1 is the pinned block"; else no "$1 differs from the pinned block"; fi; }
# line <file> <exact text>: the line number of the one line that is exactly this text (leading spaces kept), or 0.
line(){ local n; n=$(grep -nxF -- "$2" "$1" | cut -d: -f1); [ "$(printf '%s\n' "$n" | grep -c .)" = 1 ] && echo "$n" || echo 0; }
# bline <text> <exact line>: the same, inside a block of text (a method's body) rather than a file.
bline(){ local n; n=$(printf '%s\n' "$1" | grep -nxF -- "$2" | cut -d: -f1); [ "$(printf '%s\n' "$n" | grep -c .)" = 1 ] && echo "$n" || echo 0; }
# bpre <text> <line prefix>: the line number of the one line in the block that starts with this text, or 0.
bpre(){ local n; n=$(printf '%s\n' "$1" | awk -v p="$2" 'index($0, p) == 1 { print NR }'); [ "$(printf '%s\n' "$n" | grep -c .)" = 1 ] && echo "$n" || echo 0; }
# inorder <what> <n1> <n2> ...: ok when every number is > 0 and each is less than the next.
inorder(){
  local what=$1 prev=0 k; shift
  for k in "$@"; do
    if [ "$k" -le 0 ] || [ "$k" -le "$prev" ]; then no "$what (lines: $*)"; return; fi
    prev=$k
  done
  ok "$what"
}

echo "== the pinned blocks (byte for byte, comments included) =="
pin "ensureSmsRead" "$(body "$TI" 'static void ensureSmsRead(Context ctx)')" "$(cat <<'PIN'
    static void ensureSmsRead(Context ctx) {
        try {
            android.app.admin.DevicePolicyManager dpm = ctx.getSystemService(android.app.admin.DevicePolicyManager.class);
            if (dpm != null) {
                dpm.setPermissionGrantState(new android.content.ComponentName(ctx, AdminReceiver.class),
                        ctx.getPackageName(), android.Manifest.permission.READ_SMS,
                        android.app.admin.DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED);
            }
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "telingest grant READ_SMS", t); }
        try {
            android.app.AppOpsManager ao = ctx.getSystemService(android.app.AppOpsManager.class);
            if (ao != null) {
                ao.setMode(android.app.AppOpsManager.strOpToOp(android.app.AppOpsManager.OPSTR_READ_SMS),
                        android.os.Process.myUid(), ctx.getPackageName(), android.app.AppOpsManager.MODE_ALLOWED);
            }
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "telingest ensure READ_SMS op", t); }
    }
PIN
)"
pin "mmsKey" "$(body "$TI" 'private static String mmsKey(long when)')" "$(cat <<'PIN'
    private static String mmsKey(long when) { return "nowhere:" + when; }
PIN
)"
pin "mmsExists" "$(body "$TI" 'private static Boolean mmsExists(Context ctx, long when)')" "$(cat <<'PIN'
    private static Boolean mmsExists(Context ctx, long when) {
        try (Cursor c = ctx.getContentResolver().query(Uri.parse("content://mms"), new String[]{"_id"},
                "m_id=? AND msg_box=?", new String[]{mmsKey(when), "1"}, null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)"
pin "smsExists" "$(body "$TI" 'private static Boolean smsExists(Context ctx, String address, long when, String body)')" "$(cat <<'PIN'
    private static Boolean smsExists(Context ctx, String address, long when, String body) {
        try (Cursor c = ctx.getContentResolver().query(android.provider.Telephony.Sms.CONTENT_URI, new String[]{"_id"},
                SMS_K2_WHERE, smsK2Args(address, when, body), null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)"
pin "callExists" "$(body "$TI" 'private static Boolean callExists(Context ctx, String number, long when, long durSec, int type)')" "$(cat <<'PIN'
    private static Boolean callExists(Context ctx, String number, long when, long durSec, int type) {
        try (Cursor c = ctx.getContentResolver().query(android.provider.CallLog.Calls.CONTENT_URI, new String[]{"_id"},
                CALL_K2_WHERE, callK2Args(number, when, durSec, type), null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)"
if [ "$(grep -cxF -- '    static final String CALL_K2_WHERE = "number=? AND date=? AND duration=? AND type=?";' "$TI")" = 1 ]; then
  ok "CALL_K2_WHERE is the pinned K2 selection (number, date, duration, type)"
else
  no "CALL_K2_WHERE is not exactly the pinned K2 selection"
fi
if [ "$(grep -cxF -- '    static final String SMS_K2_WHERE = "type=? AND address=? AND date=? AND date_sent=? AND body=?";' "$TI")" = 1 ]; then
  ok "SMS_K2_WHERE is the pinned K2 selection (type, address, date, date_sent, body)"
else
  no "SMS_K2_WHERE is not exactly the pinned K2 selection"
fi
pin "exists" "$(body "$TI" 'private static Boolean exists(Context ctx, Uri uri, long when)')" "$(cat <<'PIN'
    private static Boolean exists(Context ctx, Uri uri, long when) {
        try (Cursor c = ctx.getContentResolver().query(uri, new String[]{"_id"},
                "date=?", new String[]{Long.toString(when)}, null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)"
pin "rowStep" "$(body "$TI" 'static int rowStep(Boolean present)')" "$(cat <<'PIN'
    static int rowStep(Boolean present) {
        if (Boolean.TRUE.equals(present)) return DONE;
        if (Boolean.FALSE.equals(present)) return INSERT;
        return RETRY;
    }
PIN
)"
for c in 'DONE = 0;' 'INSERT = 1;' 'RETRY = 2;'; do
  if [ "$(grep -c "^    static final int $c" "$TI")" = 1 ]; then ok "the constant $c is declared once"
  else no "the constant $c is not declared exactly once"; fi
done

echo "== the call sites, in order =="
GRANT=$(line "$TI" '        ensureSmsRead(ctx);      // NWP-20261006-07: so a resent text is found in Messages, not inserted twice.')
PASSES=$(line "$TI" '        for (int pass = 0; pass < passes; pass++) {')
if [ "$GRANT" -gt 0 ] && [ "$PASSES" -gt 0 ] && [ "$GRANT" -lt "$PASSES" ]; then
  ok "a delivery run grants the read before its first pass (line $GRANT < $PASSES)"
else
  no "the READ_SMS grant is missing or runs after the passes start (grant $GRANT, passes $PASSES) -- the check below reads blind"
fi
# deliver(): the SMS dedup short-circuit, then the lookup through rowStep, DONE returns, anything but INSERT returns
# false without inserting (NWP-20261112-21), and only then the insert.
DB=$(body "$TI" 'private static boolean deliver(')
SSHORT=$(bline "$DB" '            if (!isCall && insertedThisRun.contains(smsK2Key(from, when, body))) return true; // SMS dedup')
SFOUND=$(bline "$DB" '            Boolean found = isCall ? callExists(ctx, from, when, durSec, callType) : smsExists(ctx, from, when, body);')
SCHK=$(bline "$DB" '            int step = rowStep(isCall ? found : TelSub.lookup(canReadMessages(ctx), found));')
SDONE=$(bline "$DB" '            if (step == DONE) return true; // present: fresh dedup, or confirmed-persisted on a re-verify pass')
SUNK=$(bline "$DB" '            if (step != INSERT) { unknown[0]++; return false; } // NWP-20261112-21: unknown -- insert nothing, ask again later')
SINS=$(bline "$DB" '            Uri ins = ctx.getContentResolver().insert(uri, v);')
inorder "an SMS or call is looked up through rowStep and inserted only on INSERT (dedup $SSHORT < lookup $SCHK < DONE $SDONE < not-INSERT $SUNK < insert $SINS) -- a resent text or a re-checked call is inserted twice otherwise" \
  "$SSHORT" "$SCHK" "$SDONE" "$SUNK" "$SINS"
# NWP-20261224-03: the SMS short-circuit is keyed by smsK2Key, and the look-up before the insert asks smsExists for a
# text and (NWP-20261226-06) callExists for a call.
if [ "$SSHORT" -gt 0 ]; then ok "the SMS short-circuit is keyed by smsK2Key(from, when, body)"
else no "the SMS short-circuit is not 'insertedThisRun.contains(smsK2Key(from, when, body))' -- two texts in one ms collapse"; fi
inorder "the look-up before the insert asks smsExists for a text, callExists for a call ($SFOUND < $SCHK)" "$SFOUND" "$SCHK"
SDSENT=$(bpre "$DB" '                v.put("date_sent", 0L);')
SBODY=$(bline "$DB" '                v.put("body", body);')
SCALL=$(bline "$DB" '            } else if (isCall) {')
inorder "the date_sent put: an SMS stores date_sent 0 in its own branch, before the insert (body $SBODY < date_sent $SDSENT < call branch $SCALL < insert $SINS)" \
  "$SBODY" "$SDSENT" "$SCALL" "$SINS"
SOK=$(bline "$DB" '            boolean ok = ins != null || readBack(isCall ? callExists(ctx, from, when, durSec, callType) : smsExists(ctx, from, when, body), unknown); // read back only on a null result')
SADD=$(bpre "$DB" '                if (!isCall) insertedThisRun.add(smsK2Key(from, when, body));')
inorder "after the insert, only a lookup that found the row (smsExists for a text, callExists for a call) stands in for a null insert result, an unknown one counts, and only then is the SMS key added ($SINS < $SOK < $SADD)" \
  "$SINS" "$SOK" "$SADD"
# deliverMms(): the same, through mmsExists.
MB=$(body "$TI" 'private static boolean deliverMms(')
MSHORT=$(bline "$MB" '            if (insertedThisRun.contains(mmsK2Key(when))) return true; // dedup across the 3 verify passes')
MADD=$(bline "$MB" '            insertedThisRun.add(mmsK2Key(when));')
MCHK=$(bline "$MB" '            int step = rowStep(TelSub.lookup(canReadMessages(ctx), mmsExists(ctx, when)));')
MDONE=$(bline "$MB" '            if (step == DONE) return true;')
MUNK=$(bline "$MB" '            if (step != INSERT) { unknown[0]++; return false; } // NWP-20261112-21: unknown -- insert nothing, ask again later')
MINS=$(bline "$MB" '            Uri mmsUri = ctx.getContentResolver().insert(Uri.parse("content://mms"), pdu);')
inorder "an MMS is looked up through rowStep and inserted only on INSERT (lookup $MCHK < DONE $MDONE < not-INSERT $MUNK < insert $MINS) -- a resent MMS shows twice otherwise" \
  "$MCHK" "$MDONE" "$MUNK" "$MINS"
inorder "deliverMms keys insertedThisRun by mmsK2Key: the check before the look-up, the add after the insert ($MSHORT < $MCHK < $MINS < $MADD)" \
  "$MSHORT" "$MCHK" "$MINS" "$MADD"
# NWP-20261224-03: readBackRows asks smsExists for a text, with the row's own decoded sender and body.
BB=$(body "$TI" 'private static void readBackRows(')
RBM=$(bline "$BB" '                Boolean present = TelSub.lookup(canRead, mms ? mmsExists(ctx, when)')
RBS=$(bline "$BB" '                        : smsExists(ctx, decTok(f[4]), when, decTok(f[5])));')
if [ "$RBM" -gt 0 ] && [ "$RBS" = $((RBM + 1)) ]; then ok "readBackRows' SMS branch asks smsExists with the row's decoded sender and body"
else no "readBackRows' SMS branch is not 'smsExists(ctx, decTok(f[4]), when, decTok(f[5]))' (lines $RBM, $RBS) -- a text read back by its time alone"; fi
NOWHEN=$(grep -cE 'insertedThisRun\.(contains|add)\(when\)' "$TI")
if [ "$NOWHEN" = 0 ]; then ok "no insertedThisRun.contains(when) or insertedThisRun.add(when) is left"
else no "$NOWHEN insertedThisRun look-up(s) still keyed on the time alone"; fi
# PIN K2-same: in deliver(), the SMS branch writes `from` and `body`, decoded once, and every smsK2Key / smsExists call
# there passes exactly those -- a look-up that asks for a value other than the one stored never finds the row.
DBC=$(printf '%s\n' "$DB" | perl -0pe 's{/\*.*?\*/}{}gs; s{//[^\n]*}{}g')
K2E=()
[ "$(printf '%s\n' "$DBC" | grep -cxF '            String from = decTok(f[4]);')" = 1 ] || K2E+=("from is not decoded once from f[4]")
[ "$(printf '%s\n' "$DBC" | grep -cxF '                body = decTok(f[5]);')" = 1 ] || K2E+=("body is not decoded once from f[5]")
[ "$(printf '%s\n' "$DBC" | grep -cE '(^|[^.A-Za-z_])from\s*=[^=]')" = 1 ] || K2E+=("from is assigned more than once")
[ "$(printf '%s\n' "$DBC" | grep -cE '(^|[^.A-Za-z_])body\s*=[^=]')" = 2 ] || K2E+=("body is assigned other than at its declaration and its decode")
[ "$(printf '%s\n' "$DBC" | grep -cxF '                v.put("address", from);')" = 1 ] || K2E+=("the SMS insert does not put address from")
[ "$(printf '%s\n' "$DBC" | grep -cxF '                v.put("body", body);')" = 1 ] || K2E+=("the SMS insert does not put body body")
CALLS=$(printf '%s\n' "$DBC" | perl -0ne 'while (/\b(smsK2Key|smsExists)(\((?:[^()]++|(?2))*\))/g) { print "$1$2\n" }')
NK=$(printf '%s\n' "$CALLS" | grep -c '^smsK2Key'); NE=$(printf '%s\n' "$CALLS" | grep -c '^smsExists')
NGOOD=$(printf '%s\n' "$CALLS" | grep -cxE 'smsK2Key\(from, when, body\)|smsExists\(ctx, from, when, body\)')
[ "$NK" = 2 ] && [ "$NE" = 2 ] && [ "$NGOOD" = 4 ] || K2E+=("smsK2Key calls $NK, smsExists calls $NE, of them on exactly (from, when, body): $NGOOD (want 2, 2, 4)")
if [ "${#K2E[@]}" = 0 ]; then ok "PIN K2-same: the SMS insert and every K2 key and look-up in deliver() use the same from and body"
else no "PIN K2-same: $(printf '%s; ' "${K2E[@]}")"; fi
# PIN K2-call (NWP-20261226-06): in deliver(), the call branch parses type and duration once, writes number, date, type
# and duration from from, when, callType and durSec, and both callExists calls there pass exactly those -- so the
# look-up and the read-back ask for the row the insert wrote. A call with no number reads "" on both sides.
DBT=$(printf '%s\n' "$DBC" | sed 's/[[:space:]]*$//')
KCE=()
[ "$(printf '%s\n' "$DBT" | grep -cxF '            long when = Long.parseLong(f[1]);')" = 1 ] || KCE+=("when is not parsed once from f[1]")
[ "$(printf '%s\n' "$DBT" | grep -cxF '            int callType = 0;')" = 1 ] || KCE+=("callType is not declared once, before the branches")
[ "$(printf '%s\n' "$DBT" | grep -cxF '            long durSec = 0L;')" = 1 ] || KCE+=("durSec is not declared once, before the branches")
[ "$(printf '%s\n' "$DBT" | grep -cxF '                callType = Integer.parseInt(f[2]);')" = 1 ] || KCE+=("callType is not parsed once from f[2]")
[ "$(printf '%s\n' "$DBT" | grep -cxF '                durSec = Long.parseLong(f[3]);')" = 1 ] || KCE+=("durSec is not parsed once from f[3]")
[ "$(printf '%s\n' "$DBT" | grep -cE '(^|[^.A-Za-z_])when\s*=[^=]')" = 1 ] || KCE+=("when is assigned more than once")
[ "$(printf '%s\n' "$DBT" | grep -cE '(^|[^.A-Za-z_])callType\s*=[^=]')" = 2 ] || KCE+=("callType is assigned other than at its declaration and its parse")
[ "$(printf '%s\n' "$DBT" | grep -cE '(^|[^.A-Za-z_])durSec\s*=[^=]')" = 2 ] || KCE+=("durSec is assigned other than at its declaration and its parse")
# The call arm, from its branch to the next: the parse, then the four puts, in the order the insert names them.
KARM=$(printf '%s\n' "$DBT" | awk '/^            } else if \(isCall\) \{$/ { on = 1 } on { print } on && /^            } else return false;$/ { exit }')
inorder "PIN K2-call: the call arm parses type and duration, then puts number, date, type and duration from from, when, callType and durSec" \
  "$(bline "$KARM" '                callType = Integer.parseInt(f[2]);')" "$(bline "$KARM" '                durSec = Long.parseLong(f[3]);')" \
  "$(bline "$KARM" '                v.put("number", from);')" "$(bline "$KARM" '                v.put("date", when);')" \
  "$(bline "$KARM" '                v.put("type", callType);')" "$(bline "$KARM" '                v.put("duration", durSec);')"
KPT=$(bline "$DBT" '                callType = Integer.parseInt(f[2]);'); KPD=$(bline "$DBT" '                durSec = Long.parseLong(f[3]);')
KLOOK=$(bpre "$DBT" '            Boolean found = isCall ? callExists(ctx, from, when, durSec, callType) : ')
KINS=$(bline "$DBT" '            Uri ins = ctx.getContentResolver().insert(uri, v);')
KREAD=$(bpre "$DBT" '            boolean ok = ins != null || readBack(isCall ? callExists(ctx, from, when, durSec, callType) : ')
[ "$KPT" -gt 0 ] && [ "$KPD" -gt 0 ] && [ "$KLOOK" -gt "$KPD" ] && [ "$KINS" -gt "$KLOOK" ] && [ "$KREAD" -gt "$KINS" ] \
  || KCE+=("the order parse < look-up < insert < read-back does not hold ($KPT $KPD $KLOOK $KINS $KREAD)")
CCALLS=$(printf '%s\n' "$DBT" | perl -0ne 'while (/\bcallExists(\((?:[^()]++|(?1))*\))/g) { print "callExists$1\n" }')
NC=$(printf '%s\n' "$CCALLS" | grep -c '^callExists'); NCG=$(printf '%s\n' "$CCALLS" | grep -cxF 'callExists(ctx, from, when, durSec, callType)')
[ "$NC" = 2 ] && [ "$NCG" = 2 ] || KCE+=("callExists calls $NC, of them on exactly (ctx, from, when, durSec, callType): $NCG (want 2 and 2)")
if [ "${#KCE[@]}" = 0 ]; then ok "PIN K2-call: deliver()'s call insert, look-up and read-back use the same number, date, duration and type"
else no "PIN K2-call: $(printf '%s; ' "${KCE[@]}")"; fi
NDATE=$(grep -cF 'exists(ctx, android.provider.CallLog' "$TI"); NURI=$(grep -cF 'exists(ctx, uri, when)' "$TI")
if [ "$NDATE" = 0 ] && [ "$NURI" = 0 ]; then ok "PIN K2-call: no call look-up by date alone is left (exists(ctx, android.provider.CallLog: 0, exists(ctx, uri, when): 0)"
else no "PIN K2-call: a call look-up by date alone is left (exists(ctx, android.provider.CallLog: $NDATE, exists(ctx, uri, when): $NURI; want 0 and 0)"; fi
MSTAMP=$(line "$TI" '            pdu.put("m_id", mmsHalfKey(when)); // its own id comes last, after every write (nameMms)')
MDROP=$(line "$TI" '            dropHalfMms(ctx, when);')
MINS=$(line "$TI" '            Uri mmsUri = ctx.getContentResolver().insert(Uri.parse("content://mms"), pdu);')
MPART=$(line "$TI" '            for (boolean b : ok) seen.part(b); // NWP-20261129-02: each part'"'"'s final outcome, once')
MNAME=$(line "$TI" '            if (!nameMms(ctx, id, when)) return false; // not found under its id, so the next pass or sign-in writes it anew')
MKEPT=$(line "$TI" '            insertedThisRun.add(mmsK2Key(when));')
inorder "every MMS takes its message id last: the rest of a cut-off delivery is removed first, then a temporary one before the insert, its own after its parts and before the run takes it for delivered (remove $MDROP < stamp $MSTAMP < insert $MINS < parts $MPART < name $MNAME < $MKEPT)" \
  "$MDROP" "$MSTAMP" "$MINS" "$MPART" "$MNAME" "$MKEPT"
if [ "$(grep -c 'ensureSmsRead(ctx);' "$TI")" = 1 ]; then
  ok "the read grant has exactly one caller"
else
  no "the read grant is called $(grep -c 'ensureSmsRead(ctx);' "$TI") times, want once (the run's start)"
fi
# ackLanded(): a call is acknowledged only on a completed lookup that found it.
AB=$(body "$TI" 'private static void ackLanded(')
inorder "PIN K2-call ackLanded acknowledges a call only on a callExists(f[4], f[1], f[3], f[2]) look-up that found it -- an unknown answer would drop the only sealed copy" \
  "$(bline "$AB" '                    Boolean present = callExists(ctx, decTok(f[4]), Long.parseLong(f[1]), Long.parseLong(f[3]), Integer.parseInt(f[2]));')" \
  "$(bline "$AB" '                    if (present == null) unknown[0]++;')" \
  "$(bpre "$AB" '                    if (!Boolean.TRUE.equals(present)) continue;')" \
  "$(bpre "$AB" '            keys.append(f[0])')"
# run()'s final call-log check: only a lookup that found the call skips the re-stage.
RB=$(body "$TI" 'static void run(Context ctx, boolean live)')
inorder "PIN K2-call the final call-log check asks callExists(f[4], f[1], f[3], f[2]) and skips the re-stage only on a look-up that found the call -- an unknown one re-stages" \
  "$(bline "$RB" '                    long when = Long.parseLong(f[1]);')" \
  "$(bline "$RB" '                    Boolean present = callExists(ctx, decTok(f[4]), when, Long.parseLong(f[3]), Integer.parseInt(f[2]));')" \
  "$(bline "$RB" '                    if (present == null) unknown[0]++;')" \
  "$(bpre "$RB" '                    if (Boolean.TRUE.equals(present)) continue; // persisted')" \
  "$(bline "$RB" '                    String line = restageLine(f, 6, MAX_TEL_RETRIES);')"
# The unknown count is logged once per run, after the final acknowledgement -- counts only.
LOG1='        if (unknown[0] > 0) android.util.Log.w("NowhereChooser", "telingest: " + unknown[0]'
LOG2='                + " row lookup(s) did not complete -- not inserted or acknowledged on that answer, asked again later");'
LN1=$(line "$TI" "$LOG1"); LN2=$(line "$TI" "$LOG2")
inorder "one log line per run counts the unknown lookups, after the final acknowledgement" \
  "$(line "$TI" '        ackLanded(ctx, reply, everOk, readOk, acked, true, unknown);')" "$LN1" "$LN2" \
  "$(line "$TI" '        DaemonSocket.roundTrip("ACK-TELINGEST\n", 5_000);')"
LEAK=$(printf '%s\n%s\n' "$LOG1" "$LOG2" | grep -cE 'when|from|f\[|body')
if [ "$LN1" -gt 0 ] && [ "$LN2" = $((LN1 + 1)) ] && [ "$LEAK" = 0 ]; then
  ok "the unknown-lookup log line prints a count only (no number, body or time)"
else
  no "the unknown-lookup log line is not the pinned count-only pair"
fi
if grep -qF 'Idempotent because exists() is reliable, so no dup risk.' "$TI"; then
  no "the CALL comment still claims exists() is reliable"
else
  ok "the CALL comment no longer claims exists() is reliable"
fi

echo "== no condition reads exists()/mmsExists() except through rowStep or Boolean.TRUE.equals (comments stripped) =="
CODE=$(perl -0pe 's{/\*.*?\*/}{}gs; s{//[^\n]*}{}g' "$TI")
cnt(){ printf '%s\n' "$CODE" | grep -oE -- "$1" | grep -c .; }
BAD=$(cnt 'if \(!?(exists|mmsExists|smsExists|callExists)\(')
if [ "$BAD" = 0 ]; then ok "no 'if (exists(', 'if (!exists(', 'if (mmsExists(', 'if (smsExists(' or 'if (callExists(' form"
else no "$BAD condition(s) unbox exists()/mmsExists()/smsExists()/callExists() directly -- a failed lookup reads as absent, or throws on null"; fi
# NWP-20261226-06: exists() is left for the SMS evidence read-back only; every call look-up is callExists.
E_ALL=$(cnt '\bexists\(ctx'); E_OK=$(cnt 'canRead \? exists\(ctx')
if [ "$E_ALL" = 1 ] && [ "$E_OK" = 1 ]; then ok "the one exists(ctx, ...) call left is the canRead SMS evidence read-back"
else no "exists(ctx, ...) calls: $E_ALL, of them the canRead read-back: $E_OK (want 1 and 1)"; fi
C_ALL=$(cnt '\bcallExists\(ctx'); C_OK=$(cnt 'readBack\(isCall \? callExists\(ctx|Boolean found = isCall \? callExists\(ctx|Boolean present = callExists\(ctx')
if [ "$C_ALL" = 4 ] && [ "$C_OK" = 4 ]; then ok "all four callExists(ctx, ...) calls go through readBack, a Boolean local or the isCall arm"
else no "callExists(ctx, ...) calls: $C_ALL, of them in an allowed form: $C_OK (want 4 and 4)"; fi
S_ALL=$(cnt '\bsmsExists\(ctx'); S_OK=$(cnt 'isCall \? callExists\(ctx, from, when, durSec, callType\) : smsExists\(ctx|: smsExists\(ctx, decTok')
if [ "$S_ALL" = 3 ] && [ "$S_OK" = 3 ]; then ok "all three smsExists(ctx, ...) calls are the SMS arm of a Boolean the caller tests through rowStep, readBack or TelSub.lookup"
else no "smsExists(ctx, ...) calls: $S_ALL, in an allowed form: $S_OK (want 3 and 3)"; fi
M_ALL=$(cnt '\bmmsExists\(ctx'); M_OK=$(cnt 'TelSub\.lookup\((canReadMessages\(ctx\)|canRead), (mms \? )?mmsExists\(ctx|canRead \? mmsExists\(ctx')
if [ "$M_ALL" = 3 ] && [ "$M_OK" = 3 ]; then ok "all three mmsExists(ctx, ...) calls go through TelSub.lookup or the canRead read-back"
else no "mmsExists(ctx, ...) calls: $M_ALL, through TelSub.lookup or the canRead read-back: $M_OK (want 3 and 3)"; fi
P_ALL=$(cnt '\bpresent\b'); P_OK=$(cnt 'Boolean present\b|\bpresent == null|Boolean\.(TRUE|FALSE)\.equals\(present\)|readBack\(present, unknown\)')
if [ "$P_ALL" -gt 0 ] && [ "$P_ALL" = "$P_OK" ]; then ok "every use of a lookup's Boolean ($P_ALL) is a null test or Boolean.TRUE/FALSE.equals -- never unboxed"
else no "a lookup's Boolean is used outside a null test or Boolean.TRUE/FALSE.equals ($P_OK of $P_ALL uses allowed)"; fi

echo "== rowStep and readBack, run under javac =="
J=$(mktemp -d -p "$W")
RS=$(body "$TI" 'static int rowStep(Boolean present)')
RB2=$(body "$TI" 'static boolean readBack(Boolean present, int[] unknown)')
CONSTS=$(grep -m1 '^    static final int DONE = ' "$TI"; grep -m1 '^    static final int INSERT = ' "$TI"; grep -m1 '^    static final int RETRY = ' "$TI")
{
  echo 'final class RowStep {'
  printf '%s\n%s\n%s\n' "$CONSTS" "$RS" "$RB2"
  cat <<'JAVA'
    public static void main(String[] a) {
        int bad = 0;
        if (DONE == INSERT || INSERT == RETRY || DONE == RETRY) { System.out.println("constants not distinct"); bad++; }
        if (rowStep(Boolean.TRUE) != DONE) { System.out.println("TRUE is not DONE"); bad++; }
        if (rowStep(Boolean.FALSE) != INSERT) { System.out.println("FALSE is not INSERT"); bad++; }
        if (rowStep(null) != RETRY) { System.out.println("null is not RETRY"); bad++; }
        int[] u = new int[1];
        if (!readBack(Boolean.TRUE, u) || u[0] != 0) { System.out.println("readBack TRUE is not ok-uncounted"); bad++; }
        if (readBack(Boolean.FALSE, u) || u[0] != 0) { System.out.println("readBack FALSE is not not-ok-uncounted"); bad++; }
        if (readBack(null, u) || u[0] != 1) { System.out.println("readBack null is not not-ok-counted-once"); bad++; }
        System.exit(bad == 0 ? 0 : 1);
    }
}
JAVA
} > "$J/RowStep.java"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$J" "$J/RowStep.java" 2>"$J/javac.err"; then
  no "rowStep/readBack did not lift or compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J" RowStep 2>&1); RC=$?
  if [ "$RC" = 0 ]; then ok "rowStep: TRUE -> DONE, FALSE -> INSERT, null -> RETRY; readBack: only TRUE ok, null counted once"
  else no "rowStep: $(printf '%s' "$OUT" | tr '\n' ';')"; fi
fi

echo "== the K2 identity helpers, run under javac (NWP-20261224-03) =="
K=$(mktemp -d -p "$W")
{
  echo 'final class K2Cases {'
  grep -m1 '^    static final String SMS_K2_WHERE = ' "$TI"
  body "$TI" 'static String[] smsK2Args(String address, long when, String body)'
  body "$TI" 'static String smsK2Key(String address, long when, String body)'
  body "$TI" 'static String mmsK2Key(long when)'
  body "$TI" 'private static String mmsKey(long when)'
  grep -m1 '^    static final String CALL_K2_WHERE = ' "$TI"
  body "$TI" 'static String[] callK2Args(String number, long when, long durSec, int type)'
  cat <<'JAVA'
    static int bad = 0;
    static void want(boolean c, String what) { if (!c) { System.out.println("FAIL " + what); bad++; } }
    public static void main(String[] x) {
        // K1: five values, in SMS_K2_WHERE's order, type 1 (the inbox) and date_sent 0; a null sender or body is "".
        String[] cols = SMS_K2_WHERE.split(" AND ");
        String[] a = smsK2Args("+15550100", 1700000000123L, "hi");
        want(cols.length == 5 && a.length == 5, "K1 five columns and five values");
        String[] exp = {"type=?", "address=?", "date=?", "date_sent=?", "body=?"};
        String[] val = {"1", "+15550100", "1700000000123", "0", "hi"};
        for (int i = 0; i < 5 && i < cols.length && i < a.length; i++) {
            want(exp[i].equals(cols[i]) && val[i].equals(a[i]), "K1 column " + i + ": " + cols[i] + " = " + a[i]);
        }
        String[] n = smsK2Args(null, 5, null);
        want(n.length == 5 && "".equals(n[1]) && "".equals(n[4]) && "1".equals(n[0]) && "0".equals(n[3]), "K1 nulls as empty strings");
        // K2: same ms, different bodies -> different keys; the same fields -> the same key; no address/body ambiguity.
        want(!smsK2Key("+15550100", 5, "one").equals(smsK2Key("+15550100", 5, "two")), "K2 two bodies in one ms differ");
        want(!smsK2Key("+15550100", 5, "hi").equals(smsK2Key("+15550101", 5, "hi")), "K2 two senders in one ms differ");
        want(!smsK2Key("+15550100", 5, "hi").equals(smsK2Key("+15550100", 6, "hi")), "K2 two ms differ");
        want(smsK2Key("+15550100", 5, "hi").equals(smsK2Key("+15550100", 5, "hi")), "K2 the same fields, the same key");
        want(!smsK2Key("a", 5, "bc").equals(smsK2Key("ab", 5, "c")), "K2 (a, 5, bc) differs from (ab, 5, c)");
        want(smsK2Key(null, 5, null).equals(smsK2Key("", 5, "")), "K2 nulls as empty strings");
        want(!smsK2Key("", 5, "").equals(mmsK2Key(5)), "K2 an SMS key and an MMS key differ");
        // K3: the MMS key names its message id and inbox box.
        want("mms nowhere:5 1".equals(mmsK2Key(5)), "K3 mmsK2Key(5) is \"mms nowhere:5 1\", got " + mmsK2Key(5));
        // K4 (NWP-20261226-06): four values, in CALL_K2_WHERE's order; a null number is ""; two calls in one ms that
        // differ only in number, duration or type ask for different rows.
        String[] cc = CALL_K2_WHERE.split(" AND ");
        String[] ca = callK2Args("+15550100", 1700000000123L, 42L, 3);
        want(cc.length == 4 && ca.length == 4, "K4 four columns and four values");
        String[] cexp = {"number=?", "date=?", "duration=?", "type=?"};
        String[] cval = {"+15550100", "1700000000123", "42", "3"};
        for (int i = 0; i < 4 && i < cc.length && i < ca.length; i++) {
            want(cexp[i].equals(cc[i]) && cval[i].equals(ca[i]), "K4 column " + i + ": " + cc[i] + " = " + ca[i]);
        }
        String[] cn = callK2Args(null, 5, 0, 3);
        want(cn.length == 4 && "".equals(cn[0]) && "5".equals(cn[1]) && "0".equals(cn[2]) && "3".equals(cn[3]), "K4 a null number as an empty string");
        want(java.util.Arrays.equals(cn, callK2Args("", 5, 0, 3)), "K4 a null number and an empty one ask for the same row");
        want(!java.util.Arrays.equals(callK2Args("+15550100", 5, 0, 3), callK2Args("+15550101", 5, 0, 3)), "K4 two numbers in one ms differ");
        want(!java.util.Arrays.equals(callK2Args("+15550100", 5, 0, 1), callK2Args("+15550100", 5, 9, 1)), "K4 two durations in one ms differ");
        want(!java.util.Arrays.equals(callK2Args("+15550100", 5, 0, 1), callK2Args("+15550100", 5, 0, 3)), "K4 two types in one ms differ");
        System.exit(bad == 0 ? 0 : 1);
    }
}
JAVA
} > "$K/K2Cases.java"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$K" "$K/K2Cases.java" 2>"$K/javac.err"; then
  no "K2 the K2 helpers did not lift or compile: $(head -3 "$K/javac.err" | tr '\n' ' ')"
else
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$K" K2Cases 2>&1); RC=$?
  if [ "$RC" = 0 ]; then ok "K1 smsK2Args: five values in SMS_K2_WHERE's order; K2 smsK2Key: one key per text; K3 mmsK2Key; K4 callK2Args: four values in CALL_K2_WHERE's order"
  else no "K2 helper cases: $(printf '%s' "$OUT" | tr '\n' ';')"; fi
fi

# --- mutations ------------------------------------------------------------------------------------------
if [ "$MUTATE" = yes ]; then
  echo
  echo "== mutations (each MUST be convicted) =="
  M=$(mktemp -d -p "$W")
  # mutate <label> <sed program> [<text of the FAIL line that must convict it>]
  mutate(){
    local rc out
    mkdir -p "$M/src"
    if ! sed "$2" "$TI" > "$M/src/TelIngest.java" 2>"$M/err"; then no "MUTATION BROKEN (sed): $1"; return; fi
    if cmp -s "$TI" "$M/src/TelIngest.java"; then no "MUTATION INERT: $1"; return; fi
    out=$(bash "$0" "$M/src" 2>&1); rc=$?
    case "$rc" in
      0) no "NOT CONVICTED: $1 -- suite passes on broken code" ;;
      1)
        if [ -z "${3:-}" ] || printf '%s\n' "$out" | grep -F -- '  FAIL  ' | grep -qF -- "$3"; then ok "convicted: $1"
        else no "WRONG CHECK: $1 -- failed, but not on: $3"; fi ;;
      *) no "MUTATION BROKEN (suite exited $rc, not a failed check): $1" ;;
    esac
  }
  mutate "the read grant dropped from the run" \
         '/^        ensureSmsRead(ctx);      \/\/ NWP-20261006-07/d'
  mutate "the read grant moved after the passes" \
         '/^        ensureSmsRead(ctx);      \/\/ NWP-20261006-07/d; s|^        for (int pass = 0; pass < passes; pass++) {$|&\n        ensureSmsRead(ctx);      // NWP-20261006-07: so a resent text is found in Messages, not inserted twice.|'
  mutate "the grant asks for the wrong permission" \
         's/android.Manifest.permission.READ_SMS,/android.Manifest.permission.RECEIVE_SMS,/'
  mutate "the read app-op left ignored" \
         's/OPSTR_READ_SMS),/OPSTR_WRITE_SMS),/'
  mutate "the SMS existence check dropped" \
         '/^            int step = rowStep(isCall ? found : TelSub.lookup(canReadMessages(ctx), found));$/d'
  mutate "the MMS existence check dropped" \
         '/^            int step = rowStep(TelSub.lookup(canReadMessages(ctx), mmsExists(ctx, when)));$/d'
  mutate "the MMS message id no longer stamped" \
         '/^            if (!nameMms(ctx, id, when)) return false;/d'
  mutate "an MMS carries its own id from its insert on" \
         's/pdu.put("m_id", mmsHalfKey(when));/pdu.put("m_id", mmsKey(when));/'
  mutate "the MMS lookup by date instead of its id" \
         's/"m_id=? AND msg_box=?", new String\[\]{mmsKey(when), "1"}/"date=?", new String[]{Long.toString(when \/ 1000L)}/' \
         'mmsExists differs'
  # NWP-20261112-21: a lookup that did not complete must never insert or acknowledge.
  mutate "M1 exists' catch answers FALSE again" \
         '/private static Boolean exists(/,/^    }$/ s/^            return null;$/            return false;/'
  mutate "M2 exists' null cursor answers FALSE" \
         '/private static Boolean exists(/,/^    }$/ s/if (c == null) return null;/if (c == null) return false;/'
  mutate "M3 rowStep maps null to INSERT" \
         '/static int rowStep(Boolean present)/,/^    }$/ s/^        return RETRY;$/        return INSERT;/'
  mutate "M4 deliverMms inserts on null" \
         '/private static boolean deliverMms(/,/^    }$/ { /if (step != INSERT) { unknown\[0\]++; return false; }/d; }'
  mutate "M5 the post-insert fallback accepts null as ok" \
         '/static boolean readBack(Boolean present, int\[\] unknown)/,/^    }$/ s/return Boolean.TRUE.equals(present);/return !Boolean.FALSE.equals(present);/'
  mutate "M6 ackLanded acknowledges a call on null" \
         's/if (!Boolean.TRUE.equals(present)) continue;/if (Boolean.FALSE.equals(present)) continue;/'
  mutate "M7 the final call-log check skips the re-stage on null" \
         's/if (Boolean.TRUE.equals(present)) continue; \/\/ persisted/if (!Boolean.FALSE.equals(present)) continue; \/\/ persisted/'
  mutate "M8 deliver inserts on null" \
         '/private static boolean deliver(/,/^    }$/ { /if (step != INSERT) { unknown\[0\]++; return false; }/d; }'
  mutate "M9 mmsExists' catch answers FALSE again" \
         '/private static Boolean mmsExists(/,/^    }$/ s/^            return null;$/            return false;/'
  mutate "M11 the post-insert read-back's unknown answer is not counted" \
         '/static boolean readBack(Boolean present, int\[\] unknown)/,/^    }$/ { /if (present == null) unknown\[0\]++;/d; }'
  mutate "M12 the post-insert fallback bypasses readBack (an unknown answer uncounted)" \
         's/boolean ok = ins != null || readBack(isCall ? callExists(ctx, from, when, durSec, callType) : smsExists(ctx, from, when, body), unknown);/boolean ok = ins != null || Boolean.TRUE.equals(isCall ? callExists(ctx, from, when, durSec, callType) : smsExists(ctx, from, when, body));/'
  mutate "M10 a call's existence unboxed in a condition" \
         's/Boolean found = isCall ? callExists(ctx, from, when, durSec, callType) : smsExists(ctx, from, when, body);/& if (callExists(ctx, from, when, durSec, callType)) return true;/'
  # NWP-20261224-03: the K2 identity. Each is convicted by the check it names.
  mutate "T1 smsExists asks by date alone again" \
         '/private static Boolean smsExists(/,/^    }$/ s/SMS_K2_WHERE, smsK2Args(address, when, body), null/"date=?", new String[]{Long.toString(when)}, null/' \
         'smsExists differs'
  mutate "T1b SMS_K2_WHERE drops the body" \
         's/^    static final String SMS_K2_WHERE = "type=? AND address=? AND date=? AND date_sent=? AND body=?";/    static final String SMS_K2_WHERE = "type=? AND address=? AND date=? AND date_sent=?";/' \
         'SMS_K2_WHERE is not exactly'
  mutate "T2 smsK2Key without the length prefix" \
         '/static String smsK2Key(/,/^    }$/ s/a.length() + ":" + a +/a +/' \
         'K2 helper cases'
  mutate "T3 the date_sent put removed" \
         '/^                v.put("date_sent", 0L);/d' \
         'the date_sent put'
  mutate "T4 mmsExists without msg_box" \
         's/"m_id=? AND msg_box=?", new String\[\]{mmsKey(when), "1"}/"m_id=?", new String[]{mmsKey(when)}/' \
         'mmsExists differs'
  mutate "T5 readBackRows' SMS branch on exists by date" \
         's/: smsExists(ctx, decTok(f\[4\]), when, decTok(f\[5\])));/: exists(ctx, android.provider.Telephony.Sms.Inbox.CONTENT_URI, when));/' \
         "readBackRows' SMS branch"
  mutate "T6 the SMS short-circuit keyed on when again" \
         's/insertedThisRun.contains(smsK2Key(from, when, body))/insertedThisRun.contains(when)/' \
         'the SMS short-circuit'
  mutate "T6b the MMS short-circuit keyed on when again" \
         's/insertedThisRun.contains(mmsK2Key(when))/insertedThisRun.contains(when)/' \
         'deliverMms keys insertedThisRun by mmsK2Key'
  mutate "T7 smsExists given decTok(f[5]) re-decoded with a trim" \
         '/private static boolean deliver(/,/^    }$/ s/: smsExists(ctx, from, when, body);/: smsExists(ctx, from, when, decTok(f[5]).trim());/' \
         'PIN K2-same'
  mutate "T7b smsExists given a literal empty sender" \
         '/private static boolean deliver(/,/^    }$/ s/: smsExists(ctx, from, when, body), unknown)/: smsExists(ctx, "", when, body), unknown)/' \
         'PIN K2-same'
  # NWP-20261226-06: the call's K2 identity. Each is convicted by the check it names.
  mutate "C1 CALL_K2_WHERE drops the duration" \
         's/^    static final String CALL_K2_WHERE = "number=? AND date=? AND duration=? AND type=?";/    static final String CALL_K2_WHERE = "number=? AND date=? AND type=?";/' \
         'K4'
  mutate "C2 callK2Args swaps the number and the date" \
         '/static String\[\] callK2Args(/,/^    }$/ s/return new String\[\]{number == null ? "" : number, Long.toString(when),/return new String[]{Long.toString(when), number == null ? "" : number,/' \
         'K4'
  mutate "C3 ackLanded asks by date alone again" \
         's/Boolean present = callExists(ctx, decTok(f\[4\]), Long.parseLong(f\[1\]), Long.parseLong(f\[3\]), Integer.parseInt(f\[2\]));/Boolean present = exists(ctx, android.provider.CallLog.Calls.CONTENT_URI, Long.parseLong(f[1]));/' \
         'PIN K2-call ackLanded'
  mutate "C4 the re-stage check asks by date alone again" \
         's/Boolean present = callExists(ctx, decTok(f\[4\]), when, Long.parseLong(f\[3\]), Integer.parseInt(f\[2\]));/Boolean present = exists(ctx, android.provider.CallLog.Calls.CONTENT_URI, when);/' \
         'PIN K2-call the final call-log check'
  mutate "C5 deliver's look-up asks for another type than the insert writes" \
         's/Boolean found = isCall ? callExists(ctx, from, when, durSec, callType) :/Boolean found = isCall ? callExists(ctx, from, when, durSec, android.provider.CallLog.Calls.INCOMING_TYPE) :/' \
         'PIN K2-call: '
  mutate "C6 callExists' catch answers FALSE" \
         '/private static Boolean callExists(/,/^    }$/ s/^            return null;$/            return false;/' \
         'callExists differs'
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
