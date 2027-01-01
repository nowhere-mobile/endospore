#!/usr/bin/env bash
# test-rec-call-plan-java.sh [<chooser src dir>] [--mutate] -- the session applies the agent's merged call plan
# (NWP-20261225-05; convergence slice 3, chooser half; docs/multi-device-convergence.md 6.3, 10 row 3) and its merged
# SMS plan (NWP-20261228-07; convergence slice 4, the chooser's SMS half; 6.3, 10 row 4).
#
# WHY THIS IS COMMITTED. At sign-in the login daemon serves GET-REC-PLAN: the call-log ops (delete, set read flags,
# insert) that bring this session's call log to the profile's merged #rec call records. The chooser applies them
# through the call-log provider (RecCallApply.java) and answers REC-PLAN-DONE with the counts. A plan read wrongly is
# data loss on a call log the user can see: a delete matched on the wrong row, a call inserted twice, or a partial
# reply applied as if it were whole. No other suite exercises this plan; test-tel-dedup.sh pins TelIngest's own
# look-ups, which this slice does not change.
#
# RecCallPlan.java is pure (java.* only), so it is compiled and RUN under javac with the cases below:
#   J1 a reply with one op of each kind parses, in order, with every field kept; `OK 0` + `END` is an empty plan
#   J2 a reply that is not a plan is null: a wrong count, a missing END, an op out of order, a 6-field `i`, upper-case
#      or odd hex, a `?` field, an empty field, a 20-digit integer, `NONE`, an empty list, null
#   J3 number(): hex -> UTF-8 text, `x` -> "", `-` -> null
#   J4 where()/args(): a NULL field is `<col> IS NULL` and has no argument, every other field `<col>=?` with one
# RecCallApply.java and CredentialService.java need the Android SDK, so their wiring is checked in the source:
#   J5 RecCallApply.run reads GET-REC-PLAN, grants, then runs the delete, flag and insert loops in that order, and
#      sends REC-PLAN-DONE once, after the three loops; CredentialService runs RecCallApply.run only in the
#      non-live telingest branch, after TelIngest.run, inside the try whose finally ends the unit.
#
# THE SMS HALF (NWP-20261228-07). At sign-in the daemon also serves GET-REC-TEXT-PLAN for the kind sms: the same three
# kinds of op over the SMS rows (identity type, address, date, date_sent, body; flags read, seen, locked). The chooser
# applies them through the Telephony provider (RecSmsApply.java) and answers REC-TEXT-PLAN-DONE. The same harms apply,
# on the user's texts. RecSmsPlan.java is pure and runs under javac:
#   S1 a reply with one op of each kind parses, in order, with all eight fields kept; `OK 0` + `END` is an empty plan
#   S2 a reply that is not a plan is null: a wrong count, a missing END, an op out of order, a wrong field count, an
#      unknown op, upper-case or odd hex, `?` in any field, an empty field in any field, a 20-digit integer, `NONE`,
#      `ERR`, an empty list, null
#   S3 text(): hex -> UTF-8 text, `x` -> "", `-` -> null
#   S4 where()/args() over type, address, date, date_sent, body: a NULL field is `<col> IS NULL` with no argument
#   S5 RecSmsApply.run asks GET-REC-TEXT-PLAN for sms only, grants, runs the delete, flag and insert loops in that
#      order, looks up before each insert (an unknown look-up is a failure), writes the eight columns, sends
#      REC-TEXT-PLAN-DONE once after the three loops and logs its five counts only; CredentialService runs it right
#      after RecCallApply.run in the non-live branch.
#
# THE CONTACT HALF (NWP-20261229-05; convergence slice 5, the chooser's contact half; 8, 10 row 5). At sign-in the
# daemon also serves GET-REC-RECORD-PLAN for the kind contact: delete a contact by its Nowhere id, replace its rows, or
# insert it with its id, each r and i op followed by its k `+` data rows. The chooser applies them through
# ContactsContract (RecContactApply.java) and answers REC-RECORD-PLAN-DONE. A plan read wrongly deletes or rewrites the
# user's contacts; a photo rewritten every round moves its digest for ever. RecContactPlan.java is pure and runs under
# javac:
#   C1 a reply with one op of each kind parses, in order, with every row and field kept; `OK 0` + `END` is empty
#   C2 a reply that is not a plan is null: a wrong count, a missing END, an op out of order, a k with missing or extra
#      `+` lines, a `+` line of 16 or 18 fields, a `+` outside an op, an empty, non-hex, odd, upper-case or `?` nid,
#      a `?` or empty field, a row of the private id or group-membership mimetype, `NONE`, `ERR`, an empty list, null
#   C3 text() and blob(): hex -> UTF-8 or bytes, `x` -> empty, `-` -> null; diff() keeps equal rows (a photo row
#      with a local data14 too), turns a changed row into one delete and one insert, matches a repeated row once per
#      copy, tells NULL from empty, and changes neither list
#   C4 RecContactApply.run asks GET-REC-RECORD-PLAN for contact only, grants, runs the delete, replace and insert loops
#      in that order and sends REC-RECORD-PLAN-DONE once after them; a look-up that does not complete is a failure; a
#      replace never reads the id or group-membership rows, so it never deletes them; an insert looks up its nid
#      first and writes ACCOUNT_NAME and ACCOUNT_TYPE NULL and the id row; it logs its four counts only
#   C5 CredentialService runs RecContactApply.run right after RecMintApply.run in the non-live branch.
#
# THE EVENT HALF (NWP-20261229-06; convergence slice 5, the chooser's event half; 8, 10 row 5). At sign-in the daemon
# also serves GET-REC-RECORD-PLAN for the kind event: delete, replace and insert ops over the events of LOCAL calendars,
# by UID_2445, each r or i with the nineteen fields calendar-rows prints (reminders and attendees included). The chooser
# applies them through the calendar provider (RecEventApply.java) and answers REC-RECORD-PLAN-DONE. A wrong plan is lost
# or doubled events, or a write into a synced account's calendar. RecEventPlan.java is pure and runs under javac:
#   E1 a reply with one op of each kind parses, in order, with every field kept; `OK 0` + `END` is an empty plan
#   E2 a reply that is not a plan is null: a wrong count, a missing END, an op out of order, a d of other than one
#      field, an r or i of other than nineteen, deleted not `0`, a uid that is not hex, a malformed or unsorted
#      reminders or attendees list, upper-case or odd hex, `?` or an empty field in any field, `NONE`, `ERR`, null
#   E3 text(); reminders() -> (minutes, method) rows; attendees() -> (email, name, relationship, type, status) rows,
#      NULL, empty and repeated rows kept; COLS is the fifteen content columns in calendar-rows' order
#   E4 RecEventApply.run asks GET-REC-RECORD-PLAN for event only, returns on null, grants, runs the delete, replace and
#      insert loops in that order, finds an event only among LOCAL calendars (a pinned look-up that answers null when
#      it does not complete), inserts only into the lowest LOCAL calendar and only after its look-up, updates by the
#      event's URI with no selection, sends REC-RECORD-PLAN-DONE once after the three loops and logs its four counts
#      only
#   E5 CredentialService runs it in the non-live branch, after RecMintApply.run, inside the try.
# RecEventApply.java also runs under javac against stand-ins of the Android classes it uses, whose ContentResolver
# models the calendar provider (LOCAL and synced calendars; an applyBatch that rolls back when an op throws):
#   EA1-EA3 an i whose reminder or attendee insert fails leaves no event and no child, and is counted failed; the same
#      plan then inserts it whole, into the lowest LOCAL calendar; a held UID is skipped
#   EA4-EA6 an r whose reminder or attendee insert fails keeps the event's old content, reminders and attendees; the
#      same plan then replaces all three, through the event's URI with no selection
#   EA7-EA9 a d deletes the local event; a synced event is never found; the plan ask, NONE, the counts-only log line
#
# A PHONE THAT REFUSES THE WRITE (2026-12-25). In a session whose profile owns no SIM of the phone Android refuses
# every app the call log and Messages, and says so by no exception: a query answers an empty cursor, an insert the uri
# with /0 at its end, a delete or an update 0. Taken for ordinary answers that was "2 inserted, 0 failed" for two calls
# that were never written, and the next save recorded both as deleted for every phone. RecWrite.java holds the two
# questions the call and the SMS applier now ask. Both run under javac against model providers that can refuse:
#   RF1 a pass whose ops (or whose write op alone) are refused does nothing and counts every op failed
#   RF2 an insert whose answer ends in /0 is failed, also when the op check saw nothing
#   RF3 a refused look-up is not "absent": a row already there is not inserted a second time
#   RF4 a row stored but not shown to this session, or gone right after its insert, is inserted and not in the count of
#       the rows seen, which is what the agent goes by
#   RF5 with nothing refused every op is done and every insert seen; the same inserts again are found, not doubled
#   RF6 a delete that moves nothing is failed while the row is still there, and no failure when there is none
#   RF8 every log line holds five counts only
#   RF9 a refusal that begins or ends in the middle of a pass: what did not happen is failed
#
# THE MMS HALF (NWP-20261229-07). The daemon also serves GET-REC-TEXT-PLAN for the kind mms: the same three kinds of op
# over the `pdu` rows (m_id msg_box date date_sent read seen locked addrs texts media). The chooser applies them through
# the Telephony provider (RecMmsApply.java), text-only MMS only in v1. A plan read wrongly loses or doubles a message
# the user can see. RecMmsPlan.java is pure and runs under javac:
#   M7 a reply with one op of each kind parses, in order, with all ten fields kept; `OK 0` + `END` is an empty plan
#   M8 a reply that is not a plan is null: a wrong count, a missing END, an op out of order, a wrong field count, an
#      unknown op, upper-case or odd hex, `?` or an empty value in any field, a 20-digit integer, a malformed addrs or
#      texts list, a malformed media count, `NONE`, `ERR`, an empty list, null
#   M9 where()/args() over m_id and msg_box, and with m_id NULL also date and date_sent (a NULL field is `<col> IS
#      NULL` with no argument); addrs() and texts() decode the lists in order and keep NULL as null
#   M10 RecMmsApply.run asks GET-REC-TEXT-PLAN for mms only, grants, runs the delete, flag and insert loops in that
#      order, counts before a NULL-m_id delete and skips more than one match, skips an insert whose media is not 0,
#      looks up before each insert, writes the addr rows and one text/plain part a text through
#      TelIngest.insertMmsPart (empty name, non-null bytes, a NULL text set back with a one-row update), deletes the
#      pdu row on a failed child write, sends REC-TEXT-PLAN-DONE once after the loops and logs its five counts only;
#      TelIngest.insertMmsPart is package-private
#   M11 CredentialService runs RecMmsApply.run right after RecSmsApply.run, in the non-live branch.
#
# A MESSAGE THAT IS NOT WRITTEN, OR NOT WHOLE (2026-12-25). In a session whose profile owns no SIM of the phone Android refuses
# every app Messages, and says so by no exception: a query answers an empty cursor, an insert the uri with /0 at its end, a
# delete or an update 0. And a pass can end anywhere: Android stops the app, or restarts. RecMmsApply runs under javac
# against a model provider that can refuse, and that can stop answering at any question:
#   RF1 a pass whose ops (or whose write op alone) are refused does nothing and counts every op failed
#   RF2 an insert whose answer ends in /0 is failed, also when the op check saw nothing and the message has no child row
#   RF3 a refused look-up is not "absent": a message already there is not inserted a second time
#   RF4 a message stored but not shown to this session is inserted and not in the count of the messages seen
#   RF5 with nothing refused every op is done and every insert seen; the same inserts again are found, not doubled
#   RF6 a delete that moves nothing is failed while the row is still there, and no failure when there is none
#   RF7 a refused addr or part insert fails the message, and no row of it stays
#   RF8 the log line holds five counts only
#   RF9 a refusal that begins or ends in the middle of a pass: what did not happen is failed
#   RF10 a pass that ends at any question leaves the message absent, without a part, or whole; the next pass makes it whole,
#       once, with each address and each text once
#
#   bash test-rec-call-plan-java.sh            # the cases
#   bash test-rec-call-plan-java.sh --mutate   # ... plus mutants that must each be CONVICTED
#
# javac/java come from PATH, then the build VM's prebuilt JDK 21. Without a JDK the suite FAILS (exit 2): a suite that
# skips reads green on a runner that never ran it.
#
# Exit: 0 pass, 1 a check failed, 2 setup (no file, no JDK, no perl).
set -uo pipefail

MUTATE=no; SRC=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SRC="$a" ;; esac; done
SRC="${SRC:-$(dirname "$0")/src/com/nowhere/chooser}"
PLAN="$SRC/RecCallPlan.java"
APPLY="$SRC/RecCallApply.java"
CRED="$SRC/CredentialService.java"
SPLAN="$SRC/RecSmsPlan.java"
SAPPLY="$SRC/RecSmsApply.java"
CPLAN="$SRC/RecContactPlan.java"
CAPPLY="$SRC/RecContactApply.java"
EPLAN="$SRC/RecEventPlan.java"
EAPPLY="$SRC/RecEventApply.java"
MPLAN="$SRC/RecMmsPlan.java"
MAPPLY="$SRC/RecMmsApply.java"
TELI="$SRC/TelIngest.java"
RWRITE="$SRC/RecWrite.java"
for f in "$PLAN" "$APPLY" "$CRED" "$SPLAN" "$SAPPLY" "$CPLAN" "$CAPPLY" "$EPLAN" "$EAPPLY" "$MPLAN" "$MAPPLY" "$TELI" "$RWRITE"; do [ -f "$f" ] || { echo "no such file: $f" >&2; exit 2; }; done
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-rec-call-plan-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v perl >/dev/null 2>&1 || { echo "test-rec-call-plan-java: FAIL -- no perl; this suite did NOT run" >&2; exit 2; }

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# --- J1-J4: RecCallPlan under javac ------------------------------------------------------------------------------
echo "== RecCallPlan.java under javac =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src"
cp "$PLAN" "$J/src/RecCallPlan.java"
cat > "$J/src/Cases.java" <<'EOF'
package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;

public class Cases {
    static int fails = 0;

    static void check(String label, boolean cond) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label); fails++; }
    }

    static List<String> L(String... s) { return Arrays.asList(s); }

    /** parse() that reports a throw as a failure of the case, not of the run. */
    static Object parse(List<String> r) {
        try { return RecCallPlan.parse(r); } catch (Throwable t) { return t; }
    }

    static boolean isNull(List<String> r) { return parse(r) == null; }

    static final String D = "d\t2b3434\t1700000000000\t12\t1";
    static final String F = "f\tx\t1700000000001\t0\t3\t0\t1";
    static final String I = "i\t-\t1700000000002\t-\t2\t1\t0";

    static boolean same(RecCallPlan.Op o, char k, String... f) {
        return o.kind == k && f[0].equals(o.number) && f[1].equals(o.date) && f[2].equals(o.duration)
                && f[3].equals(o.type) && java.util.Objects.equals(f.length > 4 ? f[4] : null, o.isNew)
                && java.util.Objects.equals(f.length > 5 ? f[5] : null, o.isRead);
    }

    public static void main(String[] a) {
        // J1
        Object p = parse(L("OK 3", D, F, I, "END"));
        boolean j1 = p instanceof RecCallPlan.Plan;
        if (j1) {
            RecCallPlan.Plan pl = (RecCallPlan.Plan) p;
            j1 = pl.deletes.size() == 1 && pl.flags.size() == 1 && pl.inserts.size() == 1
                    && same(pl.deletes.get(0), 'd', "2b3434", "1700000000000", "12", "1")
                    && same(pl.flags.get(0), 'f', "x", "1700000000001", "0", "3", "0", "1")
                    && same(pl.inserts.get(0), 'i', "-", "1700000000002", "-", "2", "1", "0");
        }
        check("J1 one op of each kind parses in order with every field", j1);
        Object p0 = parse(L("OK 0", "END"));
        check("J1 OK 0 + END is an empty plan", p0 instanceof RecCallPlan.Plan
                && ((RecCallPlan.Plan) p0).deletes.isEmpty() && ((RecCallPlan.Plan) p0).flags.isEmpty()
                && ((RecCallPlan.Plan) p0).inserts.isEmpty());
        Object p2 = parse(L("OK 4", D, D, I, I, "END"));
        check("J1 repeated ops of one kind parse", p2 instanceof RecCallPlan.Plan
                && ((RecCallPlan.Plan) p2).deletes.size() == 2 && ((RecCallPlan.Plan) p2).inserts.size() == 2);
        check("J1 a 19-digit and a negative integer parse",
                parse(L("OK 1", "d\tx\t-9223372036854775808\t9999999999999999999\t1", "END")) instanceof RecCallPlan.Plan);

        // J2
        check("J2 a count one too high is null", isNull(L("OK 4", D, F, I, "END")));
        check("J2 a count one too low is null", isNull(L("OK 2", D, F, I, "END")));
        check("J2 a missing END is null", isNull(L("OK 3", D, F, I)));
        check("J2 a line after END is null", isNull(L("OK 3", D, F, I, "END", D)));
        check("J2 an f before a d is null", isNull(L("OK 3", F, D, I, "END")));
        check("J2 an i before an f is null", isNull(L("OK 2", I, F, "END")));
        check("J2 an i before a d is null", isNull(L("OK 2", I, D, "END")));
        check("J2 a 6-field i is null", isNull(L("OK 1", "i\t-\t1\t2\t3\t1", "END")));
        check("J2 a 6-field d is null", isNull(L("OK 1", "d\tx\t1\t2\t3\t1", "END")));
        check("J2 an unknown op is null", isNull(L("OK 1", "u\tx\t1\t2\t3", "END")));
        check("J2 upper-case hex is null", isNull(L("OK 1", "d\t2B\t1\t2\t3", "END")));
        check("J2 odd hex is null", isNull(L("OK 1", "d\t2b3\t1\t2\t3", "END")));
        check("J2 a ? number is null", isNull(L("OK 1", "d\t?\t1\t2\t3", "END")));
        check("J2 a ? integer is null", isNull(L("OK 1", "i\tx\t1\t?\t3\t1\t0", "END")));
        check("J2 an empty field is null", isNull(L("OK 1", "d\tx\t\t2\t3", "END")));
        check("J2 a 20-digit integer is null", isNull(L("OK 1", "d\tx\t12345678901234567890\t2\t3", "END")));
        check("J2 a signed + integer is null", isNull(L("OK 1", "d\tx\t+1\t2\t3", "END")));
        check("J2 a malformed header is null", isNull(L("OK  1", D, "END")) && isNull(L("OK 01", D, "END"))
                && isNull(L("OK -1", "END")) && isNull(L("ok 1", D, "END")));
        check("J2 NONE is null", isNull(L("NONE")));
        check("J2 an empty list is null", isNull(L()));
        check("J2 null is null", isNull(null));

        // J3
        check("J3 hex decodes to its UTF-8 text", "+44".equals(RecCallPlan.number("2b3434"))
                && "é".equals(RecCallPlan.number("c3a9")));
        check("J3 x is the empty number", "".equals(RecCallPlan.number("x")));
        check("J3 - is the NULL number", RecCallPlan.number("-") == null);

        // J4
        RecCallPlan.Op nul = new RecCallPlan.Op('d', "-", "1700000000000", "12", "1", null, null);
        check("J4 a NULL number is number IS NULL", "number IS NULL AND date=? AND duration=? AND type=?"
                .equals(RecCallPlan.where(nul)));
        check("J4 a NULL number leaves three args", Arrays.equals(new String[]{"1700000000000", "12", "1"},
                RecCallPlan.args(nul)));
        RecCallPlan.Op all = new RecCallPlan.Op('i', "2b3434", "5", "-", "2", "1", "0");
        check("J4 a NULL duration is duration IS NULL", "number=? AND date=? AND duration IS NULL AND type=?"
                .equals(RecCallPlan.where(all)));
        check("J4 the args are the decoded values in order", Arrays.equals(new String[]{"+44", "5", "2"},
                RecCallPlan.args(all)));
        RecCallPlan.Op empty = new RecCallPlan.Op('d', "x", "-", "0", "-", null, null);
        check("J4 an empty number is number=? with an empty arg", "number=? AND date IS NULL AND duration=? AND type IS NULL"
                .equals(RecCallPlan.where(empty)) && Arrays.equals(new String[]{"", "0"}, RecCallPlan.args(empty)));

        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$J/out" "$J/src/RecCallPlan.java" "$J/src/Cases.java" 2>"$J/javac.err"; then
  no "J0 RecCallPlan.java and its cases did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.Cases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "J0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = 0 ]; then no "J0 the case run exited $RC with no failed case"; fi
fi

# --- S1-S4: RecSmsPlan under javac -------------------------------------------------------------------------------
echo "== RecSmsPlan.java under javac =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src"
cp "$SPLAN" "$J/src/RecSmsPlan.java"
cat > "$J/src/SmsCases.java" <<'EOF'
package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;

public class SmsCases {
    static int fails = 0;

    static void check(String label, boolean cond) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label); fails++; }
    }

    static List<String> L(String... s) { return Arrays.asList(s); }

    /** parse() that reports a throw as a failure of the case, not of the run. */
    static Object parse(List<String> r) {
        try { return RecSmsPlan.parse(r); } catch (Throwable t) { return t; }
    }

    static boolean isNull(List<String> r) { return parse(r) == null; }

    static final String D = "d\t1\t2b3434\t1700000000000\t0\t6869\t1\t1\t0";
    static final String F = "f\t2\tx\t1700000000001\t1700000000000\tx\t1\t0\t-";
    static final String I = "i\t1\t-\t1700000000002\t-\t-\t0\t1\t1";

    static boolean same(RecSmsPlan.Op o, char k, String... f) {
        return o.kind == k && f[0].equals(o.type) && f[1].equals(o.address) && f[2].equals(o.date)
                && f[3].equals(o.dateSent) && f[4].equals(o.body) && f[5].equals(o.read) && f[6].equals(o.seen)
                && f[7].equals(o.locked);
    }

    /** The one-op reply whose op is D with field k (1..8) replaced by v. */
    static List<String> withField(int k, String v) {
        String[] f = D.split("\t", -1);
        f[k] = v;
        return L("OK 1", String.join("\t", f), "END");
    }

    static RecSmsPlan.Op op(String type, String address, String date, String dateSent, String body) {
        return new RecSmsPlan.Op('d', type, address, date, dateSent, body, "0", "0", "0");
    }

    public static void main(String[] a) {
        // S1
        Object p = parse(L("OK 3", D, F, I, "END"));
        boolean s1 = p instanceof RecSmsPlan.Plan;
        if (s1) {
            RecSmsPlan.Plan pl = (RecSmsPlan.Plan) p;
            s1 = pl.deletes.size() == 1 && pl.flags.size() == 1 && pl.inserts.size() == 1
                    && same(pl.deletes.get(0), 'd', "1", "2b3434", "1700000000000", "0", "6869", "1", "1", "0")
                    && same(pl.flags.get(0), 'f', "2", "x", "1700000000001", "1700000000000", "x", "1", "0", "-")
                    && same(pl.inserts.get(0), 'i', "1", "-", "1700000000002", "-", "-", "0", "1", "1");
        }
        check("S1 one op of each kind parses in order with all eight fields", s1);
        Object p0 = parse(L("OK 0", "END"));
        check("S1 OK 0 + END is an empty plan", p0 instanceof RecSmsPlan.Plan
                && ((RecSmsPlan.Plan) p0).deletes.isEmpty() && ((RecSmsPlan.Plan) p0).flags.isEmpty()
                && ((RecSmsPlan.Plan) p0).inserts.isEmpty());
        Object p2 = parse(L("OK 4", D, D, I, I, "END"));
        check("S1 repeated ops of one kind parse", p2 instanceof RecSmsPlan.Plan
                && ((RecSmsPlan.Plan) p2).deletes.size() == 2 && ((RecSmsPlan.Plan) p2).inserts.size() == 2);
        check("S1 a 19-digit and a negative integer parse",
                parse(withField(3, "-9223372036854775808")) instanceof RecSmsPlan.Plan
                && parse(withField(4, "9999999999999999999")) instanceof RecSmsPlan.Plan);

        // S2
        check("S2 a count one too high is null", isNull(L("OK 4", D, F, I, "END")));
        check("S2 a count one too low is null", isNull(L("OK 2", D, F, I, "END")));
        check("S2 a missing END is null", isNull(L("OK 3", D, F, I)));
        check("S2 a line after END is null", isNull(L("OK 3", D, F, I, "END", D)));
        check("S2 an f before a d is null", isNull(L("OK 3", F, D, I, "END")));
        check("S2 an i before an f is null", isNull(L("OK 2", I, F, "END")));
        check("S2 an i before a d is null", isNull(L("OK 2", I, D, "END")));
        check("S2 a 7-field op is null", isNull(L("OK 1", "d\t1\tx\t1\t0\tx\t1\t1", "END")));
        check("S2 a 9-field op is null", isNull(L("OK 1", D + "\t0", "END")));
        check("S2 a call-plan op is null", isNull(L("OK 1", "d\t2b3434\t1700000000000\t12\t1", "END")));
        check("S2 an unknown op is null", isNull(L("OK 1", "u" + D.substring(1), "END"))
                && isNull(L("OK 1", "D" + D.substring(1), "END")));
        check("S2 upper-case hex is null", isNull(withField(2, "2B")) && isNull(withField(5, "6A")));
        check("S2 odd hex is null", isNull(withField(2, "2b3")) && isNull(withField(5, "686")));
        for (int k = 1; k <= 8; k++) {
            check("S2 a ? in field " + k + " is null", isNull(withField(k, "?")));
            check("S2 an empty field " + k + " is null", isNull(withField(k, "")));
        }
        check("S2 a 20-digit integer is null", isNull(withField(3, "12345678901234567890")));
        check("S2 a signed + integer is null", isNull(withField(1, "+1")));
        check("S2 hex in an integer field is null", isNull(withField(6, "x")));
        check("S2 a malformed header is null", isNull(L("OK  1", D, "END")) && isNull(L("OK 01", D, "END"))
                && isNull(L("OK -1", "END")) && isNull(L("ok 1", D, "END")));
        check("S2 NONE is null", isNull(L("NONE")));
        check("S2 ERR is null", isNull(L("ERR")));
        check("S2 an empty list is null", isNull(L()));
        check("S2 null is null", isNull(null));

        // S3
        check("S3 hex decodes to its UTF-8 text", "+44".equals(RecSmsPlan.text("2b3434"))
                && "é".equals(RecSmsPlan.text("c3a9")));
        check("S3 x is the empty text", "".equals(RecSmsPlan.text("x")));
        check("S3 - is the NULL text", RecSmsPlan.text("-") == null);

        // S4
        RecSmsPlan.Op all = op("1", "2b3434", "5", "0", "6869");
        check("S4 every field set is five =? in K2 order",
                "type=? AND address=? AND date=? AND date_sent=? AND body=?".equals(RecSmsPlan.where(all)));
        check("S4 the args are the decoded values in order",
                Arrays.equals(new String[]{"1", "+44", "5", "0", "hi"}, RecSmsPlan.args(all)));
        RecSmsPlan.Op nt = op("-", "2b3434", "5", "0", "6869");
        check("S4 a NULL type is type IS NULL", "type IS NULL AND address=? AND date=? AND date_sent=? AND body=?"
                .equals(RecSmsPlan.where(nt)) && Arrays.equals(new String[]{"+44", "5", "0", "hi"}, RecSmsPlan.args(nt)));
        RecSmsPlan.Op na = op("1", "-", "5", "-", "6869");
        check("S4 a NULL address and date_sent are IS NULL",
                "type=? AND address IS NULL AND date=? AND date_sent IS NULL AND body=?".equals(RecSmsPlan.where(na))
                && Arrays.equals(new String[]{"1", "5", "hi"}, RecSmsPlan.args(na)));
        RecSmsPlan.Op nb = op("1", "2b3434", "-", "0", "-");
        check("S4 a NULL date and body are IS NULL",
                "type=? AND address=? AND date IS NULL AND date_sent=? AND body IS NULL".equals(RecSmsPlan.where(nb))
                && Arrays.equals(new String[]{"1", "+44", "0"}, RecSmsPlan.args(nb)));
        RecSmsPlan.Op empty = op("1", "x", "5", "0", "x");
        check("S4 an empty address and body are =? with empty args",
                "type=? AND address=? AND date=? AND date_sent=? AND body=?".equals(RecSmsPlan.where(empty))
                && Arrays.equals(new String[]{"1", "", "5", "0", ""}, RecSmsPlan.args(empty)));

        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$J/out" "$J/src/RecSmsPlan.java" "$J/src/SmsCases.java" 2>"$J/javac.err"; then
  no "S0 RecSmsPlan.java and its cases did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  SF=$FAIL
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.SmsCases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "S0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = "$SF" ]; then no "S0 the case run exited $RC with no failed case"; fi
fi

# --- C1-C3: RecContactPlan under javac ---------------------------------------------------------------------------
echo "== RecContactPlan.java under javac =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src"
cp "$CPLAN" "$J/src/RecContactPlan.java"
cat > "$J/src/ContactCases.java" <<'EOF'
package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public class ContactCases {
    static int fails = 0;

    static void check(String label, boolean cond) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label); fails++; }
    }

    static List<String> L(String... s) { return Arrays.asList(s); }

    /** parse() that reports a throw as a failure of the case, not of the run. */
    static Object parse(List<String> r) {
        try { return RecContactPlan.parse(r); } catch (Throwable t) { return t; }
    }

    static boolean isNull(List<String> r) { return parse(r) == null; }

    static String hx(String s) {
        StringBuilder b = new StringBuilder();
        for (byte x : s.getBytes(StandardCharsets.UTF_8)) b.append(String.format("%02x", x & 0xff));
        return b.toString();
    }

    static final String NAME = hx("vnd.android.cursor.item/name");
    static final String PHONE = hx("vnd.android.cursor.item/phone_v2");
    static final String PHOTO = hx("vnd.android.cursor.item/photo");

    /** A `+` line: the mimetype, then data1.. as given, the rest `-`. */
    static String row(String mime, String... data) {
        String[] f = new String[17];
        f[0] = "+";
        f[1] = mime;
        for (int k = 2; k < 17; k++) f[k] = k - 2 < data.length ? data[k - 2] : "-";
        return String.join("\t", f);
    }

    static final String D = "d\t6e31";
    static final String R = "r\t6e32\t2";
    static final String RA = row(NAME, hx("Ada"), "x");
    static final String RB = row(PHONE, hx("+44"), "32");
    static final String I = "i\t6e33\t1";
    static final String IA = row(PHOTO, "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "ff00");

    /** The one-op reply `i 6e33 1` whose row is RB with field k (0 mimetype .. 15 data15) replaced by v. */
    static List<String> withField(int k, String v) {
        String[] f = RB.split("\t", -1);
        f[k + 1] = v;
        return L("OK 2", I, String.join("\t", f), "END");
    }

    static byte[][] cells(String line) {
        return RecContactPlan.cells(Arrays.copyOfRange(line.split("\t", -1), 1, 17));
    }

    static boolean diffIs(List<byte[][]> local, List<byte[][]> record, int[] drop, int[] add) {
        try {
            RecContactPlan.Diff d = RecContactPlan.diff(local, record);
            return Arrays.equals(drop, d.dropLocal) && Arrays.equals(add, d.addRecord);
        } catch (Throwable t) {
            return false;
        }
    }

    static List<byte[][]> rows(byte[][]... r) { return new ArrayList<>(Arrays.asList(r)); }

    public static void main(String[] a) {
        // C1
        Object p = parse(L("OK 6", D, R, RA, RB, I, IA, "END"));
        boolean c1 = p instanceof RecContactPlan.Plan;
        if (c1) {
            RecContactPlan.Plan pl = (RecContactPlan.Plan) p;
            c1 = pl.deletes.equals(L("6e31")) && pl.replaces.size() == 1 && pl.inserts.size() == 1
                    && "6e32".equals(pl.replaces.get(0).nid) && pl.replaces.get(0).rows.size() == 2
                    && Arrays.equals(RA.split("\t", -1), prefix(pl.replaces.get(0).rows.get(0)))
                    && Arrays.equals(RB.split("\t", -1), prefix(pl.replaces.get(0).rows.get(1)))
                    && "6e33".equals(pl.inserts.get(0).nid) && pl.inserts.get(0).rows.size() == 1
                    && Arrays.equals(IA.split("\t", -1), prefix(pl.inserts.get(0).rows.get(0)));
        }
        check("C1 one op of each kind parses in order with every row and field", c1);
        Object p0 = parse(L("OK 0", "END"));
        check("C1 OK 0 + END is an empty plan", p0 instanceof RecContactPlan.Plan
                && ((RecContactPlan.Plan) p0).deletes.isEmpty() && ((RecContactPlan.Plan) p0).replaces.isEmpty()
                && ((RecContactPlan.Plan) p0).inserts.isEmpty());
        Object pk = parse(L("OK 4", D, D, "r\t6e32\t0", "i\t6e33\t0", "END"));
        check("C1 repeated ops and a k of 0 parse", pk instanceof RecContactPlan.Plan
                && ((RecContactPlan.Plan) pk).deletes.size() == 2
                && ((RecContactPlan.Plan) pk).replaces.get(0).rows.isEmpty()
                && ((RecContactPlan.Plan) pk).inserts.get(0).rows.isEmpty());

        // C2
        check("C2 a count one too high is null", isNull(L("OK 7", D, R, RA, RB, I, IA, "END")));
        check("C2 a count one too low is null", isNull(L("OK 5", D, R, RA, RB, I, IA, "END")));
        check("C2 a count of the ops only is null", isNull(L("OK 3", D, R, RA, RB, I, IA, "END")));
        check("C2 a missing END is null", isNull(L("OK 6", D, R, RA, RB, I, IA)));
        check("C2 a line after END is null", isNull(L("OK 6", D, R, RA, RB, I, IA, "END", D)));
        check("C2 an r before a d is null", isNull(L("OK 4", R, RA, RB, D, "END")));
        check("C2 an i before an r is null", isNull(L("OK 5", I, IA, R, RA, RB, "END")));
        check("C2 an i before a d is null", isNull(L("OK 3", I, IA, D, "END")));
        check("C2 an r with a missing + line is null", isNull(L("OK 2", R, RA, "END"))
                && isNull(L("OK 4", R, RA, I, IA, "END")));
        check("C2 an r with an extra + line is null", isNull(L("OK 4", "r\t6e32\t1", RA, RB, "END"))
                && isNull(L("OK 4", R, RA, RB, RA, "END")));
        check("C2 an i with an extra + line is null", isNull(L("OK 3", "i\t6e33\t0", IA, IA, "END")));
        check("C2 a + outside an op is null", isNull(L("OK 2", D, RA, "END")) && isNull(L("OK 1", RA, "END")));
        check("C2 a 16-field + line is null", isNull(L("OK 2", I, RB.substring(0, RB.lastIndexOf('\t')), "END")));
        check("C2 an 18-field + line is null", isNull(L("OK 2", I, RB + "\t-", "END")));
        check("C2 an empty nid is null", isNull(L("OK 1", "d\t", "END")) && isNull(L("OK 1", "i\t\t0", "END")));
        check("C2 a non-hex nid is null", isNull(L("OK 1", "d\tx", "END")) && isNull(L("OK 1", "d\t-", "END"))
                && isNull(L("OK 1", "d\tzz", "END")) && isNull(L("OK 1", "r\t?\t0", "END")));
        check("C2 an odd or upper-case nid is null", isNull(L("OK 1", "d\t6e3", "END"))
                && isNull(L("OK 1", "d\t6E31", "END")));
        check("C2 a bad k is null", isNull(L("OK 1", "r\t6e32\t01", "END")) && isNull(L("OK 1", "r\t6e32\t-1", "END"))
                && isNull(L("OK 1", "r\t6e32\t?", "END")) && isNull(L("OK 1", "r\t6e32\t", "END")));
        check("C2 an op of the wrong field count is null", isNull(L("OK 1", "d\t6e31\t0", "END"))
                && isNull(L("OK 1", "r\t6e32", "END")) && isNull(L("OK 1", "i\t6e33\t0\t0", "END")));
        check("C2 an unknown op is null", isNull(L("OK 1", "f\t6e31", "END")) && isNull(L("OK 1", "D\t6e31", "END"))
                && isNull(L("OK 1", "", "END")));
        for (int k = 0; k < 16; k++) {
            check("C2 a ? in row field " + k + " is null", isNull(withField(k, "?")));
            check("C2 an empty row field " + k + " is null", isNull(withField(k, "")));
        }
        check("C2 upper-case or odd hex in a row is null", isNull(withField(1, "2B")) && isNull(withField(15, "ff0")));
        check("C2 a private id row is null", isNull(withField(0, hx("vnd.android.cursor.item/vnd.nowhere.id"))));
        check("C2 a group-membership row is null", isNull(withField(0, hx("vnd.android.cursor.item/group_membership"))));
        check("C2 a malformed header is null", isNull(L("OK  1", D, "END")) && isNull(L("OK 01", D, "END"))
                && isNull(L("OK -1", "END")) && isNull(L("ok 1", D, "END")));
        check("C2 NONE is null", isNull(L("NONE")));
        check("C2 ERR is null", isNull(L("ERR")));
        check("C2 an empty list is null", isNull(L()));
        check("C2 null is null", isNull(null));

        // C3
        check("C3 text() decodes hex to its UTF-8 text", "+44".equals(RecContactPlan.text("2b3434"))
                && "é".equals(RecContactPlan.text("c3a9")));
        check("C3 text(): x is empty, - is NULL", "".equals(RecContactPlan.text("x")) && RecContactPlan.text("-") == null);
        check("C3 blob() decodes hex to its bytes", Arrays.equals(new byte[]{(byte) 0xff, 0}, RecContactPlan.blob("ff00")));
        check("C3 blob(): x is empty, - is NULL", RecContactPlan.blob("x").length == 0 && RecContactPlan.blob("-") == null);
        byte[][] ra = cells(RA), rb = cells(RB), photo = cells(IA);
        check("C3 cells(): x is empty, - is NULL", ra[2] != null && ra[2].length == 0 && ra[3] == null);
        check("C3 equal rows are kept, in any order", diffIs(rows(ra, rb), rows(cells(RB), cells(RA)),
                new int[0], new int[0]));
        byte[][] localPhoto = photo.clone();
        localPhoto[14] = "7".getBytes(StandardCharsets.UTF_8);
        check("C3 equal rows are kept: a photo row with a local data14 too", diffIs(rows(ra, localPhoto),
                rows(cells(IA), cells(RA)), new int[0], new int[0]));
        check("C3 diff changes neither list", localPhoto[14] != null && localPhoto[14].length == 1);
        byte[][] rb2 = cells(row(PHONE, hx("+45"), "32"));
        check("C3 a changed row is one delete and one insert", diffIs(rows(ra, rb), rows(cells(RA), rb2),
                new int[]{1}, new int[]{1}));
        byte[][] otherPhoto = cells(row(PHOTO, "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "-", "ff01"));
        check("C3 a changed photo is one delete and one insert", diffIs(rows(photo), rows(otherPhoto),
                new int[]{0}, new int[]{0}));
        check("C3 a repeated local row is matched once per copy", diffIs(rows(ra, cells(RA)), rows(cells(RA)),
                new int[]{1}, new int[0]));
        check("C3 a repeated record row is matched once per copy", diffIs(rows(ra), rows(cells(RA), cells(RA)),
                new int[0], new int[]{1}));
        byte[][] emptyNull = cells(row(NAME, hx("Ada"), "-"));
        check("C3 NULL and empty are different cells", diffIs(rows(ra), rows(emptyNull), new int[]{0}, new int[]{0}));
        check("C3 no local rows inserts every record row", diffIs(rows(), rows(ra, rb), new int[0], new int[]{0, 1}));
        check("C3 no record rows deletes every local row", diffIs(rows(ra, rb), rows(), new int[]{0, 1}, new int[0]));

        System.exit(fails == 0 ? 0 : 1);
    }

    /** A parsed row with the `+` back in front, to compare with its wire line. */
    static String[] prefix(String[] row) {
        String[] f = new String[row.length + 1];
        f[0] = "+";
        System.arraycopy(row, 0, f, 1, row.length);
        return f;
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$J/out" "$J/src/RecContactPlan.java" "$J/src/ContactCases.java" 2>"$J/javac.err"; then
  no "C0 RecContactPlan.java and its cases did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  CF=$FAIL
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.ContactCases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "C0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = "$CF" ]; then no "C0 the case run exited $RC with no failed case"; fi
fi

# --- E1-E3: RecEventPlan under javac -----------------------------------------------------------------------------
echo "== RecEventPlan.java under javac =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src"
cp "$EPLAN" "$J/src/RecEventPlan.java"
cat > "$J/src/EventCases.java" <<'EOF'
package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;

public class EventCases {
    static int fails = 0;

    static void check(String label, boolean cond) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label); fails++; }
    }

    static List<String> L(String... s) { return Arrays.asList(s); }

    /** parse() that reports a throw as a failure of the case, not of the run. */
    static Object parse(List<String> r) {
        try { return RecEventPlan.parse(r); } catch (Throwable t) { return t; }
    }

    static boolean isNull(List<String> r) { return parse(r) == null; }

    static final String D = "d\t616263";
    // uid deleted title eventLocation description dtstart dtend duration eventTimezone eventEndTimezone allDay rrule
    // rdate exrule exdate availability accessLevel reminders attendees
    static final String[] RF = { "616263", "0", "4d656574", "x", "-", "1700000000000", "1700003600000", "-", "555443",
            "-", "0", "465245513d4441494c59", "-", "-", "x", "0", "-", "10:1,5:1", "614062:4269:2:1:1,6340:x:-:-:-" };
    static final String R = "r\t" + String.join("\t", RF);
    static final String I = "i\t646566\t0\tx\t-\t-\t-\t-\t50543148\t-\t-\t1\t-\t-\t-\t-\t-\t1\t.\t.";

    /** The one-op reply whose op is R with field k (1..19) replaced by v. */
    static List<String> withField(int k, String v) {
        String[] f = R.split("\t", -1);
        f[k] = v;
        return L("OK 1", String.join("\t", f), "END");
    }

    public static void main(String[] a) {
        // E1
        Object p = parse(L("OK 3", D, R, I, "END"));
        boolean e1 = p instanceof RecEventPlan.Plan;
        if (e1) {
            RecEventPlan.Plan pl = (RecEventPlan.Plan) p;
            e1 = pl.deletes.size() == 1 && pl.replaces.size() == 1 && pl.inserts.size() == 1
                    && pl.deletes.get(0).kind == 'd' && "616263".equals(pl.deletes.get(0).uid)
                    && pl.deletes.get(0).fields == null
                    && pl.replaces.get(0).kind == 'r' && "616263".equals(pl.replaces.get(0).uid)
                    && Arrays.equals(RF, pl.replaces.get(0).fields)
                    && pl.inserts.get(0).kind == 'i' && "646566".equals(pl.inserts.get(0).uid)
                    && Arrays.equals(I.substring(2).split("\t", -1), pl.inserts.get(0).fields);
        }
        check("E1 one op of each kind parses in order with every field", e1);
        Object p0 = parse(L("OK 0", "END"));
        check("E1 OK 0 + END is an empty plan", p0 instanceof RecEventPlan.Plan
                && ((RecEventPlan.Plan) p0).deletes.isEmpty() && ((RecEventPlan.Plan) p0).replaces.isEmpty()
                && ((RecEventPlan.Plan) p0).inserts.isEmpty());
        Object p2 = parse(L("OK 4", D, D, I, I, "END"));
        check("E1 repeated ops of one kind parse", p2 instanceof RecEventPlan.Plan
                && ((RecEventPlan.Plan) p2).deletes.size() == 2 && ((RecEventPlan.Plan) p2).inserts.size() == 2);
        check("E1 a 19-digit and a negative integer parse",
                parse(withField(6, "-9223372036854775808")) instanceof RecEventPlan.Plan
                && parse(withField(7, "9999999999999999999")) instanceof RecEventPlan.Plan);
        check("E1 equal neighbours in a list parse", parse(withField(18, "5:1,5:1")) instanceof RecEventPlan.Plan
                && parse(withField(19, "6340:x:-:-:-,6340:x:-:-:-")) instanceof RecEventPlan.Plan);

        // E2
        check("E2 a count one too high is null", isNull(L("OK 4", D, R, I, "END")));
        check("E2 a count one too low is null", isNull(L("OK 2", D, R, I, "END")));
        check("E2 a missing END is null", isNull(L("OK 3", D, R, I)));
        check("E2 a line after END is null", isNull(L("OK 3", D, R, I, "END", D)));
        check("E2 an r before a d is null", isNull(L("OK 2", R, D, "END")));
        check("E2 an i before an r is null", isNull(L("OK 2", I, R, "END")));
        check("E2 an i before a d is null", isNull(L("OK 2", I, D, "END")));
        check("E2 a d of other than one field is null", isNull(L("OK 1", "d", "END"))
                && isNull(L("OK 1", "d\t616263\t0", "END")) && isNull(L("OK 1", "d\t", "END")));
        check("E2 an r or i of 18 or 20 fields is null", isNull(L("OK 1", R.substring(0, R.lastIndexOf('\t')), "END"))
                && isNull(L("OK 1", R + "\t.", "END")) && isNull(L("OK 1", I + "\t.", "END")));
        check("E2 an unknown op is null", isNull(L("OK 1", "u" + R.substring(1), "END"))
                && isNull(L("OK 1", "R" + R.substring(1), "END")) && isNull(L("OK 1", "dd\t616263", "END")));
        check("E2 deleted 1 is null", isNull(withField(2, "1")));
        check("E2 deleted - or 00 is null", isNull(withField(2, "-")) && isNull(withField(2, "00")));
        check("E2 a uid that is x or - is null", isNull(withField(1, "x")) && isNull(withField(1, "-"))
                && isNull(L("OK 1", "d\tx", "END")) && isNull(L("OK 1", "d\t-", "END")));
        check("E2 upper-case hex is null", isNull(withField(1, "6A")) && isNull(withField(3, "4D")) && isNull(L("OK 1", "d\t6A", "END")));
        check("E2 odd hex is null", isNull(withField(3, "4d6")) && isNull(L("OK 1", "d\t616", "END")));
        for (int k = 1; k <= 19; k++) {
            check("E2 a ? in field " + k + " is null", isNull(withField(k, "?")));
            check("E2 an empty field " + k + " is null", isNull(withField(k, "")));
        }
        check("E2 a d of ? is null", isNull(L("OK 1", "d\t?", "END")));
        check("E2 a 20-digit integer is null", isNull(withField(6, "12345678901234567890")));
        check("E2 hex in an integer field is null", isNull(withField(11, "x")));
        check("E2 unsorted reminders are null", isNull(withField(18, "5:1,10:1")));
        check("E2 a malformed reminder is null", isNull(withField(18, "10")) && isNull(withField(18, "10:1:1"))
                && isNull(withField(18, "x:1")) && isNull(withField(18, "10:?")) && isNull(withField(18, "10:1,"))
                && isNull(withField(18, ":1")) && isNull(withField(18, "10;1")) && isNull(withField(18, "10:1,,5:1")));
        check("E2 unsorted attendees are null", isNull(withField(19, "6340:x:-:-:-,614062:4269:2:1:1")));
        check("E2 a malformed attendee is null", isNull(withField(19, "6340:x:-:-")) && isNull(withField(19, "6340:x:-:-:-:-"))
                && isNull(withField(19, "6A:x:-:-:-")) && isNull(withField(19, "634:x:-:-:-"))
                && isNull(withField(19, "6340:x:1:x:1")) && isNull(withField(19, "1:x:1:1:1"))
                && isNull(withField(19, "6340::1:1:1")) && isNull(withField(19, "6340:x:?:1:1")));
        check("E2 a malformed header is null", isNull(L("OK  1", D, "END")) && isNull(L("OK 01", D, "END"))
                && isNull(L("OK -1", "END")) && isNull(L("ok 1", D, "END")));
        check("E2 NONE is null", isNull(L("NONE")));
        check("E2 ERR is null", isNull(L("ERR")));
        check("E2 an empty list is null", isNull(L()));
        check("E2 null is null", isNull(null));

        // E3
        check("E3 hex decodes to its UTF-8 text", "Meet".equals(RecEventPlan.text("4d656574"))
                && "é".equals(RecEventPlan.text("c3a9")));
        check("E3 x is the empty text", "".equals(RecEventPlan.text("x")));
        check("E3 - is the NULL text", RecEventPlan.text("-") == null);
        List<String[]> rem = RecEventPlan.reminders("10:1,5:-,5:-");
        check("E3 reminders() is (minutes, method) rows in wire order, NULL and repeats kept", rem.size() == 3
                && Arrays.equals(new String[]{"10", "1"}, rem.get(0)) && Arrays.equals(new String[]{"5", null}, rem.get(1))
                && Arrays.equals(new String[]{"5", null}, rem.get(2)));
        check("E3 reminders(.) is no rows", RecEventPlan.reminders(".").isEmpty());
        List<String[]> att = RecEventPlan.attendees("614062:4269:2:1:1,6340:x:-:-:-");
        check("E3 attendees() is (email, name, relationship, type, status) rows, decoded", att.size() == 2
                && Arrays.equals(new String[]{"a@b", "Bi", "2", "1", "1"}, att.get(0))
                && Arrays.equals(new String[]{"c@", "", null, null, null}, att.get(1)));
        check("E3 attendees(.) is no rows", RecEventPlan.attendees(".").isEmpty());
        check("E3 a NULL attendee email and name are null", Arrays.equals(new String[]{null, null, "0", "0", "0"},
                RecEventPlan.attendees("-:-:0:0:0").get(0)));
        check("E3 COLS is the fifteen content columns in calendar-rows' order", Arrays.equals(new String[]{"title",
                "eventLocation", "description", "dtstart", "dtend", "duration", "eventTimezone", "eventEndTimezone",
                "allDay", "rrule", "rdate", "exrule", "exdate", "availability", "accessLevel"}, RecEventPlan.COLS));
        StringBuilder ints = new StringBuilder();
        for (int k = 0; k < RecEventPlan.COLS.length; k++) if (RecEventPlan.intCol(k)) ints.append(RecEventPlan.COLS[k]).append(' ');
        check("E3 the integer columns are dtstart, dtend, allDay, availability, accessLevel",
                "dtstart dtend allDay availability accessLevel ".equals(ints.toString()));
        RecEventPlan.Plan pr = (RecEventPlan.Plan) parse(L("OK 1", R, "END"));
        check("E3 col(k) is the content field COLS[k]", pr != null && "4d656574".equals(pr.replaces.get(0).col(0))
                && "-".equals(pr.replaces.get(0).col(14)) && "0".equals(pr.replaces.get(0).col(13))
                && "10:1,5:1".equals(pr.replaces.get(0).fields[RecEventPlan.REMINDERS])
                && RF[18].equals(pr.replaces.get(0).fields[RecEventPlan.ATTENDEES]));

        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$J/out" "$J/src/RecEventPlan.java" "$J/src/EventCases.java" 2>"$J/javac.err"; then
  no "E0 RecEventPlan.java and its cases did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  EF=$FAIL
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.EventCases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "E0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = "$EF" ]; then no "E0 the case run exited $RC with no failed case"; fi
fi

# --- EA1-EA9: RecEventApply under javac, against a model calendar provider ---------------------------------------
# RecEventApply needs the Android SDK, so it is compiled here against stand-ins of the classes it uses. The stand-in
# ContentResolver is a model of the calendar provider: three tables, LOCAL and synced calendars, and an applyBatch
# that runs in one transaction and rolls back when an op throws (an insert that returns no row, an update whose count
# is not the expected one) -- as SQLiteContentProvider.applyBatch, which the calendar provider uses, does. A test
# switch makes every reminder or attendee insert return no row, to prove a failed child write leaves no part-written
# event (RF-001: the event committed first, and the held-UID skip then hid the lost reminder for good).
echo "== RecEventApply.java under javac, against a model provider =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src/android/content" "$J/src/android/database" "$J/src/android/net" "$J/src/android/provider" \
         "$J/src/android/os" "$J/src/android/app/admin" "$J/src/android/util" "$J/src/com/nowhere/chooser"
cp "$EPLAN" "$EAPPLY" "$J/src/com/nowhere/chooser/"
cat > "$J/src/android/Manifest.java" <<'EOF'
package android;
public final class Manifest {
    public static final class permission {
        public static final String READ_CALENDAR = "android.permission.READ_CALENDAR";
        public static final String WRITE_CALENDAR = "android.permission.WRITE_CALENDAR";
    }
}
EOF
cat > "$J/src/android/net/Uri.java" <<'EOF'
package android.net;
public final class Uri {
    final String s;
    public Uri(String s) { this.s = s; }
    @Override public String toString() { return s; }
    @Override public boolean equals(Object o) { return o instanceof Uri && ((Uri) o).s.equals(s); }
    @Override public int hashCode() { return s.hashCode(); }
}
EOF
cat > "$J/src/android/content/ContentUris.java" <<'EOF'
package android.content;
import android.net.Uri;
public final class ContentUris {
    public static Uri withAppendedId(Uri u, long id) { return new Uri(u + "/" + id); }
    public static long parseId(Uri u) { String s = u.toString(); return Long.parseLong(s.substring(s.lastIndexOf('/') + 1)); }
}
EOF
cat > "$J/src/android/content/ContentValues.java" <<'EOF'
package android.content;
import java.util.LinkedHashMap;
import java.util.Map;
public final class ContentValues {
    public final Map<String, Object> m = new LinkedHashMap<>();
    public void put(String k, String v) { m.put(k, v); }
    public void put(String k, Long v) { m.put(k, v); }
    public void put(String k, Integer v) { m.put(k, v == null ? null : Long.valueOf(v)); }
    public void putNull(String k) { m.put(k, null); }
    public Object get(String k) { return m.get(k); }
}
EOF
cat > "$J/src/android/content/OperationApplicationException.java" <<'EOF'
package android.content;
public class OperationApplicationException extends Exception {
    public OperationApplicationException(String s) { super(s); }
}
EOF
cat > "$J/src/android/os/RemoteException.java" <<'EOF'
package android.os;
public class RemoteException extends Exception {}
EOF
cat > "$J/src/android/os/UserHandle.java" <<'EOF'
package android.os;
public final class UserHandle { public static int myUserId() { return 10; } }
EOF
cat > "$J/src/android/util/Log.java" <<'EOF'
package android.util;
public final class Log {
    public static final java.util.List<String> lines = new java.util.ArrayList<>();
    public static int i(String t, String m) { lines.add(m); return 0; }
}
EOF
cat > "$J/src/android/database/Cursor.java" <<'EOF'
package android.database;
public interface Cursor extends java.io.Closeable {
    boolean moveToNext();
    String getString(int i);
    long getLong(int i);
    @Override void close();
}
EOF
cat > "$J/src/android/content/ContentProviderResult.java" <<'EOF'
package android.content;
import android.net.Uri;
public final class ContentProviderResult {
    public final Uri uri; public final Integer count;
    public ContentProviderResult(Uri uri) { this.uri = uri; this.count = null; }
    public ContentProviderResult(int count) { this.uri = null; this.count = count; }
}
EOF
cat > "$J/src/android/content/ContentProviderOperation.java" <<'EOF'
package android.content;
import android.net.Uri;
import java.util.LinkedHashMap;
import java.util.Map;
public final class ContentProviderOperation {
    public final char type; public final Uri uri;
    public final ContentValues values = new ContentValues();
    public final Map<String, Integer> backRefs = new LinkedHashMap<>();
    public String selection; public String[] selectionArgs; public Integer expectedCount;
    private ContentProviderOperation(char type, Uri uri) { this.type = type; this.uri = uri; }
    public static Builder newInsert(Uri u) { return new Builder(new ContentProviderOperation('i', u)); }
    public static Builder newUpdate(Uri u) { return new Builder(new ContentProviderOperation('u', u)); }
    public static Builder newDelete(Uri u) { return new Builder(new ContentProviderOperation('d', u)); }
    public static final class Builder {
        private final ContentProviderOperation op;
        Builder(ContentProviderOperation op) { this.op = op; }
        public Builder withValues(ContentValues v) { op.values.m.putAll(v.m); return this; }
        public Builder withValue(String k, Object v) { op.values.m.put(k, v); return this; }
        public Builder withValueBackReference(String k, int i) { op.backRefs.put(k, i); return this; }
        public Builder withSelection(String s, String[] a) { op.selection = s; op.selectionArgs = a; return this; }
        public Builder withExpectedCount(int n) { op.expectedCount = n; return this; }
        public ContentProviderOperation build() { return op; }
    }
}
EOF
cat > "$J/src/android/provider/CalendarContract.java" <<'EOF'
package android.provider;
import android.net.Uri;
public final class CalendarContract {
    public static final String AUTHORITY = "com.android.calendar";
    public static final String ACCOUNT_TYPE_LOCAL = "LOCAL";
    public static final class Calendars {
        public static final Uri CONTENT_URI = new Uri("content://com.android.calendar/calendars");
        public static final String _ID = "_id", ACCOUNT_TYPE = "account_type";
    }
    public static final class Events {
        public static final Uri CONTENT_URI = new Uri("content://com.android.calendar/events");
        public static final String _ID = "_id", ACCOUNT_TYPE = "account_type", UID_2445 = "uid2445",
                DELETED = "deleted", CALENDAR_ID = "calendar_id";
    }
    public static final class Reminders {
        public static final Uri CONTENT_URI = new Uri("content://com.android.calendar/reminders");
        public static final String EVENT_ID = "event_id", MINUTES = "minutes", METHOD = "method";
    }
    public static final class Attendees {
        public static final Uri CONTENT_URI = new Uri("content://com.android.calendar/attendees");
        public static final String EVENT_ID = "event_id", ATTENDEE_EMAIL = "attendeeEmail", ATTENDEE_NAME = "attendeeName",
                ATTENDEE_RELATIONSHIP = "attendeeRelationship", ATTENDEE_TYPE = "attendeeType",
                ATTENDEE_STATUS = "attendeeStatus";
    }
}
EOF
cat > "$J/src/android/content/ContentResolver.java" <<'EOF'
package android.content;
import android.database.Cursor;
import android.net.Uri;
import android.provider.CalendarContract;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
/** A model of the calendar provider: calendars, events, reminders and attendees, and a transactional applyBatch. */
public class ContentResolver {
    public final Map<Long, String> calendars = new TreeMap<>();
    public TreeMap<Long, Map<String, Object>> events = new TreeMap<>();
    public List<Map<String, Object>> reminders = new ArrayList<>(), attendees = new ArrayList<>();
    public long next = 100;
    /** "reminders" or "attendees": every insert into that table returns no row. */
    public String failInto;
    /** Set when an event is updated through a selection, which the real provider refuses from an app. */
    public boolean selectionUpdate;

    static String table(Uri u) { String s = u.toString().substring("content://com.android.calendar/".length());
        int k = s.indexOf('/'); return k < 0 ? s : s.substring(0, k); }
    static Long id(Uri u) { String s = u.toString().substring("content://com.android.calendar/".length());
        int k = s.indexOf('/'); return k < 0 ? null : Long.valueOf(s.substring(k + 1)); }

    public Cursor query(Uri u, String[] proj, String sel, String[] args, String sort) {
        List<Object[]> rows = new ArrayList<>();
        if (table(u).equals("events")) {
            for (Map.Entry<Long, Map<String, Object>> e : events.entrySet()) {
                Map<String, Object> r = e.getValue();
                String type = calendars.get((Long) r.get("calendar_id"));
                if (args[0].equals(r.get("uid2445")) && Long.valueOf(0).equals(r.get("deleted")) && args[1].equals(type))
                    rows.add(new Object[]{e.getKey(), type});
            }
        } else if (table(u).equals("calendars")) {
            for (Map.Entry<Long, String> e : calendars.entrySet())
                if (e.getValue().equals(args[0])) rows.add(new Object[]{e.getKey(), e.getValue()});
        } else return null;
        return new Cursor() {
            int at = -1;
            public boolean moveToNext() { return ++at < rows.size(); }
            public String getString(int i) { return (String) rows.get(at)[i]; }
            public long getLong(int i) { return (Long) rows.get(at)[i]; }
            public void close() {}
        };
    }

    public Uri insert(Uri u, ContentValues v) {
        Map<String, Object> r = new LinkedHashMap<>(v.m);
        switch (table(u)) {
            case "events":
                if (!calendars.containsKey((Long) r.get("calendar_id"))) return null;
                r.putIfAbsent("deleted", 0L);
                events.put(++next, r);
                return ContentUris.withAppendedId(u, next);
            case "reminders": case "attendees":
                if (table(u).equals(failInto) || !events.containsKey((Long) r.get("event_id"))) return null;
                (table(u).equals("reminders") ? reminders : attendees).add(r);
                return ContentUris.withAppendedId(u, ++next);
            default: return null;
        }
    }

    public int update(Uri u, ContentValues v, String sel, String[] args) {
        if (!table(u).equals("events") || id(u) == null) return 0;
        if (sel != null) { selectionUpdate = true; return 0; }
        Map<String, Object> r = events.get(id(u));
        if (r == null) return 0;
        r.putAll(v.m);
        return 1;
    }

    public int delete(Uri u, String sel, String[] args) {
        String t = table(u);
        if (t.equals("events") && id(u) != null && sel == null) {
            if (events.remove(id(u)) == null) return 0;
            reminders.removeIf(r -> id(u).equals(r.get("event_id")));
            attendees.removeIf(r -> id(u).equals(r.get("event_id")));
            return 1;
        }
        if ((t.equals("reminders") || t.equals("attendees")) && "event_id=?".equals(sel)) {
            List<Map<String, Object>> l = t.equals("reminders") ? reminders : attendees;
            int n = l.size();
            l.removeIf(r -> args[0].equals(String.valueOf(r.get("event_id"))));
            return n - l.size();
        }
        return 0;
    }

    public ContentProviderResult[] applyBatch(String authority, ArrayList<ContentProviderOperation> ops)
            throws android.os.RemoteException, OperationApplicationException {
        if (!CalendarContract.AUTHORITY.equals(authority)) throw new IllegalArgumentException("authority");
        TreeMap<Long, Map<String, Object>> e0 = new TreeMap<>();
        for (Map.Entry<Long, Map<String, Object>> e : events.entrySet()) e0.put(e.getKey(), new LinkedHashMap<>(e.getValue()));
        List<Map<String, Object>> r0 = copy(reminders), a0 = copy(attendees);
        long n0 = next;
        ContentProviderResult[] res = new ContentProviderResult[ops.size()];
        try {
            for (int i = 0; i < ops.size(); i++) {
                ContentProviderOperation o = ops.get(i);
                ContentValues v = new ContentValues();
                v.m.putAll(o.values.m);
                for (Map.Entry<String, Integer> b : o.backRefs.entrySet())
                    v.m.put(b.getKey(), ContentUris.parseId(res[b.getValue()].uri));
                if (o.type == 'i') {
                    Uri u = insert(o.uri, v);
                    if (u == null) throw new OperationApplicationException("insert failed");
                    res[i] = new ContentProviderResult(u);
                } else {
                    int n = o.type == 'u' ? update(o.uri, v, o.selection, o.selectionArgs)
                            : delete(o.uri, o.selection, o.selectionArgs);
                    if (o.expectedCount != null && o.expectedCount != n) throw new OperationApplicationException("count");
                    res[i] = new ContentProviderResult(n);
                }
            }
            return res;
        } catch (OperationApplicationException | RuntimeException t) {
            events = e0; reminders = r0; attendees = a0; next = n0;
            throw t;
        }
    }

    static List<Map<String, Object>> copy(List<Map<String, Object>> l) {
        List<Map<String, Object>> c = new ArrayList<>();
        for (Map<String, Object> m : l) c.add(new LinkedHashMap<>(m));
        return c;
    }
}
EOF
cat > "$J/src/android/content/ComponentName.java" <<'EOF'
package android.content;
public final class ComponentName { public ComponentName(Context c, Class<?> k) {} }
EOF
cat > "$J/src/android/app/admin/DevicePolicyManager.java" <<'EOF'
package android.app.admin;
public class DevicePolicyManager {
    public static final int PERMISSION_GRANT_STATE_GRANTED = 1;
    public boolean setPermissionGrantState(android.content.ComponentName a, String p, String perm, int s) { return true; }
}
EOF
cat > "$J/src/android/content/Context.java" <<'EOF'
package android.content;
public class Context {
    public final ContentResolver cr = new ContentResolver();
    public ContentResolver getContentResolver() { return cr; }
    @SuppressWarnings("unchecked")
    public <T> T getSystemService(Class<T> k) { return (T) new android.app.admin.DevicePolicyManager(); }
    public String getPackageName() { return "com.nowhere.chooser"; }
}
EOF
cat > "$J/src/com/nowhere/chooser/AdminReceiver.java" <<'EOF'
package com.nowhere.chooser;
class AdminReceiver {}
EOF
cat > "$J/src/com/nowhere/chooser/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
import java.util.ArrayList;
import java.util.List;
final class DaemonSocket {
    static List<String> reply;
    static final List<String> asked = new ArrayList<>(), sent = new ArrayList<>();
    static List<String> roundTripLinesOrNull(String msg, int cap) { asked.add(msg); return reply; }
    static String roundTrip(String msg, int cap) { sent.add(msg); return "OK\n"; }
}
EOF
cat > "$J/src/com/nowhere/chooser/ApplyCases.java" <<'EOF'
package com.nowhere.chooser;

import android.content.ContentResolver;
import android.content.Context;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public class ApplyCases {
    static int fails = 0;

    static void check(String label, boolean cond) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label); fails++; }
    }

    // uid deleted title eventLocation description dtstart dtend duration eventTimezone eventEndTimezone allDay rrule
    // rdate exrule exdate availability accessLevel reminders attendees
    static String op(char k, String uid, String title) {
        return k + "\t" + uid + "\t0\t" + title + "\tx\t-\t1700000000000\t1700003600000\t-\t555443\t-\t0\t-\t-\t-\t-\t0\t-"
                + "\t10:1,5:1\t614062:4269:2:1:1,6340:x:-:-:-";
    }

    static final String ABC = "616263", DEF = "646566";

    /** A session: calendar 3 synced, 5 and 7 LOCAL; event 40 (uid abc, title Old, one reminder, one attendee) in 5. */
    static Context session() {
        Context c = new Context();
        ContentResolver cr = c.cr;
        cr.calendars.put(3L, "com.google");
        cr.calendars.put(5L, "LOCAL");
        cr.calendars.put(7L, "LOCAL");
        Map<String, Object> e = new LinkedHashMap<>();
        e.put("calendar_id", 5L); e.put("uid2445", "abc"); e.put("deleted", 0L); e.put("title", "Old");
        cr.events.put(40L, e);
        cr.reminders.add(row("event_id", 40L, "minutes", 15L, "method", 1L));
        cr.attendees.add(row("event_id", 40L, "attendeeEmail", "old@x"));
        return c;
    }

    static Map<String, Object> row(Object... kv) {
        Map<String, Object> m = new LinkedHashMap<>();
        for (int i = 0; i < kv.length; i += 2) m.put((String) kv[i], kv[i + 1]);
        return m;
    }

    static String run(Context c, String... ops) {
        String[] r = new String[ops.length + 2];
        r[0] = "OK " + ops.length;
        System.arraycopy(ops, 0, r, 1, ops.length);
        r[r.length - 1] = "END";
        DaemonSocket.reply = Arrays.asList(r);
        DaemonSocket.sent.clear();
        try { RecEventApply.run(c); } catch (Throwable t) { return "THREW " + t; }
        return String.join("|", DaemonSocket.sent);
    }

    static String done(int i, int r, int d, int f) {
        return "REC-RECORD-PLAN-DONE\nevent\t" + i + "\t" + r + "\t" + d + "\t" + f + "\n";
    }

    static Long held(ContentResolver cr, String uid) {
        for (Map.Entry<Long, Map<String, Object>> e : cr.events.entrySet())
            if (uid.equals(e.getValue().get("uid2445"))) return e.getKey();
        return null;
    }

    static long kids(List<Map<String, Object>> l, Long ev) {
        return l.stream().filter(m -> ev != null && ev.equals(m.get("event_id"))).count();
    }

    /** Event 40 is exactly as session() made it: title Old, its one reminder (15 minutes), its one attendee. */
    static boolean old(ContentResolver cr) {
        Map<String, Object> e = cr.events.get(40L);
        return e != null && "Old".equals(e.get("title")) && kids(cr.reminders, 40L) == 1 && kids(cr.attendees, 40L) == 1
                && Long.valueOf(15).equals(cr.reminders.get(0).get("minutes")) && "old@x".equals(cr.attendees.get(0).get("attendeeEmail"));
    }

    public static void main(String[] a) {
        String I = op('i', DEF, "4e6577"), R = op('r', ABC, "4d656574");

        // EA1-EA3: an insert whose child write fails leaves no event; the same plan then inserts it whole.
        Context c = session();
        c.cr.failInto = "reminders";
        String s = run(c, I);
        check("EA1 an i whose reminder insert fails is counted failed", done(0, 0, 0, 1).equals(s));
        check("EA1 an i whose reminder insert fails leaves no event and no child", held(c.cr, "def") == null
                && c.cr.reminders.size() == 1 && c.cr.attendees.size() == 1);
        c.cr.failInto = null;
        s = run(c, I);
        Long ev = held(c.cr, "def");
        check("EA2 the same i applied again inserts the event whole", done(1, 0, 0, 0).equals(s) && ev != null
                && kids(c.cr.reminders, ev) == 2 && kids(c.cr.attendees, ev) == 2 && "New".equals(c.cr.events.get(ev).get("title")));
        check("EA2 the insert goes into the LOCAL calendar with the lowest _ID", ev != null
                && Long.valueOf(5).equals(c.cr.events.get(ev).get("calendar_id")));
        s = run(c, I);
        check("EA2 an i whose UID is held is skipped", done(0, 0, 0, 0).equals(s) && c.cr.events.size() == 2);
        c = session();
        c.cr.failInto = "attendees";
        s = run(c, I);
        check("EA3 an i whose attendee insert fails leaves no event and no child", done(0, 0, 0, 1).equals(s)
                && held(c.cr, "def") == null && c.cr.reminders.size() == 1 && c.cr.attendees.size() == 1);

        // EA4-EA6: a replace whose child write fails keeps the event as it was; the same plan then replaces it whole.
        c = session();
        c.cr.failInto = "attendees";
        s = run(c, R);
        check("EA4 an r whose attendee insert fails is counted failed", done(0, 0, 0, 1).equals(s));
        check("EA4 an r whose attendee insert fails keeps the old content, reminders and attendees", old(c.cr));
        c.cr.failInto = "reminders";
        s = run(c, R);
        check("EA5 an r whose reminder insert fails keeps the old content, reminders and attendees",
                done(0, 0, 0, 1).equals(s) && old(c.cr));
        c.cr.failInto = null;
        s = run(c, R);
        Map<String, Object> e = c.cr.events.get(40L);
        check("EA6 the same r applied again replaces content, reminders and attendees", done(0, 1, 0, 0).equals(s)
                && e != null && "Meet".equals(e.get("title")) && Long.valueOf(1700000000000L).equals(e.get("dtstart"))
                && kids(c.cr.reminders, 40L) == 2 && kids(c.cr.attendees, 40L) == 2
                && c.cr.reminders.stream().noneMatch(m -> Long.valueOf(15).equals(m.get("minutes"))));
        check("EA6 the r updates the event by its URI with no selection", !c.cr.selectionUpdate);

        // EA7-EA9: delete, the LOCAL-only look-up, the plan ask and the one log line.
        c = session();
        s = run(c, "d\t" + ABC);
        check("EA7 a d deletes the local event with its children", done(0, 0, 1, 0).equals(s) && c.cr.events.isEmpty()
                && c.cr.reminders.isEmpty() && c.cr.attendees.isEmpty());
        c = session();
        c.cr.events.get(40L).put("calendar_id", 3L);
        s = run(c, "d\t" + ABC, R, op('i', ABC, "4e6577"));
        Long loc = null;
        for (Map.Entry<Long, Map<String, Object>> x : c.cr.events.entrySet())
            if (Long.valueOf(5).equals(x.getValue().get("calendar_id"))) loc = x.getKey();
        check("EA8 a synced event is never found: d skips it, r fails, i inserts a LOCAL copy", done(1, 0, 0, 1).equals(s)
                && "Old".equals(c.cr.events.get(40L).get("title")) && kids(c.cr.reminders, 40L) == 1 && loc != null);
        check("EA9 run asks GET-REC-RECORD-PLAN for event only",
                DaemonSocket.asked.stream().allMatch("GET-REC-RECORD-PLAN\nevent\n"::equals) && !DaemonSocket.asked.isEmpty());
        DaemonSocket.reply = Arrays.asList("NONE");
        DaemonSocket.sent.clear();
        RecEventApply.run(session());
        check("EA9 no plan: nothing is sent", DaemonSocket.sent.isEmpty());
        check("EA9 every log line holds the four counts only",
                android.util.Log.lines.stream().allMatch(l -> l.matches("rec event plan: inserted [0-9]+, replaced [0-9]+, deleted [0-9]+, failed [0-9]+")));

        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$J/out" $(find "$J/src" -name '*.java') 2>"$J/javac.err"; then
  no "EA0 RecEventApply.java and its model provider did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  EF=$FAIL
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.ApplyCases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "EA0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = "$EF" ]; then no "EA0 the case run exited $RC with no failed case"; fi
fi

# --- M7-M9: RecMmsPlan under javac -------------------------------------------------------------------------------
echo "== RecMmsPlan.java under javac =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src"
cp "$MPLAN" "$J/src/RecMmsPlan.java"
cat > "$J/src/MmsCases.java" <<'EOF'
package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;

public class MmsCases {
    static int fails = 0;

    static void check(String label, boolean cond) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label); fails++; }
    }

    static List<String> L(String... s) { return Arrays.asList(s); }

    /** parse() that reports a throw as a failure of the case, not of the run. */
    static Object parse(List<String> r) {
        try { return RecMmsPlan.parse(r); } catch (Throwable t) { return t; }
    }

    static boolean isNull(List<String> r) { return parse(r) == null; }

    static final String D = "d\t3c61403e\t1\t1700000000\t0\t1\t1\t0\t137:2b3434,151:x\t6869\t0";
    static final String F = "f\t-\t2\t1700000001\t1700000000\t0\t1\t-\t.\t.\t0";
    static final String I = "i\tx\t1\t1700000002\t-\t0\t0\t1\t137:2b3434\t6869,-,x\t0";

    static boolean same(RecMmsPlan.Op o, char k, String... f) {
        return o.kind == k && f[0].equals(o.mId) && f[1].equals(o.msgBox) && f[2].equals(o.date)
                && f[3].equals(o.dateSent) && f[4].equals(o.read) && f[5].equals(o.seen) && f[6].equals(o.locked)
                && f[7].equals(o.addrs) && f[8].equals(o.texts) && f[9].equals(o.media);
    }

    /** The one-op reply whose op is D with field k (1..10) replaced by v. */
    static List<String> withField(int k, String v) {
        String[] f = D.split("\t", -1);
        f[k] = v;
        return L("OK 1", String.join("\t", f), "END");
    }

    static RecMmsPlan.Op op(String mId, String msgBox, String date, String dateSent) {
        return new RecMmsPlan.Op('d', mId, msgBox, date, dateSent, "0", "0", "0", ".", ".", "0");
    }

    static boolean addr(RecMmsPlan.Addr a, String type, String address) {
        return java.util.Objects.equals(type, a.type) && java.util.Objects.equals(address, a.address);
    }

    public static void main(String[] a) {
        // M7
        Object p = parse(L("OK 3", D, F, I, "END"));
        boolean m7 = p instanceof RecMmsPlan.Plan;
        if (m7) {
            RecMmsPlan.Plan pl = (RecMmsPlan.Plan) p;
            m7 = pl.deletes.size() == 1 && pl.flags.size() == 1 && pl.inserts.size() == 1
                    && same(pl.deletes.get(0), 'd', "3c61403e", "1", "1700000000", "0", "1", "1", "0",
                            "137:2b3434,151:x", "6869", "0")
                    && same(pl.flags.get(0), 'f', "-", "2", "1700000001", "1700000000", "0", "1", "-", ".", ".", "0")
                    && same(pl.inserts.get(0), 'i', "x", "1", "1700000002", "-", "0", "0", "1", "137:2b3434",
                            "6869,-,x", "0");
        }
        check("M7 one op of each kind parses in order with all ten fields", m7);
        Object p0 = parse(L("OK 0", "END"));
        check("M7 OK 0 + END is an empty plan", p0 instanceof RecMmsPlan.Plan
                && ((RecMmsPlan.Plan) p0).deletes.isEmpty() && ((RecMmsPlan.Plan) p0).flags.isEmpty()
                && ((RecMmsPlan.Plan) p0).inserts.isEmpty());
        Object p2 = parse(L("OK 4", D, D, I, I, "END"));
        check("M7 repeated ops of one kind parse", p2 instanceof RecMmsPlan.Plan
                && ((RecMmsPlan.Plan) p2).deletes.size() == 2 && ((RecMmsPlan.Plan) p2).inserts.size() == 2);
        check("M7 a 19-digit and a negative integer parse",
                parse(withField(3, "-9223372036854775808")) instanceof RecMmsPlan.Plan
                && parse(withField(4, "9999999999999999999")) instanceof RecMmsPlan.Plan);
        check("M7 a media count other than 0 parses (the apply refuses it)",
                parse(withField(10, "2")) instanceof RecMmsPlan.Plan
                && parse(withField(10, "123456789")) instanceof RecMmsPlan.Plan);
        check("M7 a NULL addr type and a NULL or empty addr parse",
                parse(withField(8, "-:-,137:x")) instanceof RecMmsPlan.Plan);

        // M8
        check("M8 a count one too high is null", isNull(L("OK 4", D, F, I, "END")));
        check("M8 a count one too low is null", isNull(L("OK 2", D, F, I, "END")));
        check("M8 a missing END is null", isNull(L("OK 3", D, F, I)));
        check("M8 a line after END is null", isNull(L("OK 3", D, F, I, "END", D)));
        check("M8 an f before a d is null", isNull(L("OK 3", F, D, I, "END")));
        check("M8 an i before an f is null", isNull(L("OK 2", I, F, "END")));
        check("M8 an i before a d is null", isNull(L("OK 2", I, D, "END")));
        check("M8 an op with nine fields is null", isNull(L("OK 1", D.substring(0, D.lastIndexOf('\t')), "END")));
        check("M8 an op with eleven fields is null", isNull(L("OK 1", D + "\t0", "END")));
        check("M8 an SMS op is null", isNull(L("OK 1", "d\t1\t2b3434\t1700000000000\t0\t6869\t1\t1\t0", "END")));
        check("M8 an unknown op is null", isNull(L("OK 1", "u" + D.substring(1), "END"))
                && isNull(L("OK 1", "D" + D.substring(1), "END")));
        check("M8 upper-case hex is null", isNull(withField(1, "3C61")) && isNull(withField(8, "137:2B"))
                && isNull(withField(9, "6A")));
        check("M8 odd hex is null", isNull(withField(1, "3c6")) && isNull(withField(8, "137:2b3"))
                && isNull(withField(9, "686")));
        for (int k = 1; k <= 10; k++) {
            check("M8 a ? in field " + k + " is null", isNull(withField(k, "?")));
            check("M8 an empty field " + k + " is null", isNull(withField(k, "")));
        }
        check("M8 a 20-digit integer is null", isNull(withField(3, "12345678901234567890")));
        check("M8 a signed + integer is null", isNull(withField(2, "+1")));
        check("M8 hex in an integer field is null", isNull(withField(5, "x")));
        check("M8 a malformed addrs list is null", isNull(withField(8, "137")) && isNull(withField(8, "137:"))
                && isNull(withField(8, ":2b")) && isNull(withField(8, "137:2b,")) && isNull(withField(8, ",137:2b"))
                && isNull(withField(8, "137:2b,,151:x")) && isNull(withField(8, "a:2b"))
                && isNull(withField(8, "137:2b:3c")) && isNull(withField(8, "?:2b")) && isNull(withField(8, "137:?"))
                && isNull(withField(8, ".,137:2b")) && isNull(withField(8, "..")));
        check("M8 a malformed texts list is null", isNull(withField(9, "68,")) && isNull(withField(9, ",68"))
                && isNull(withField(9, "68,,69")) && isNull(withField(9, "68,?")) && isNull(withField(9, ".,68"))
                && isNull(withField(9, "..")) && isNull(withField(9, "68 69")));
        check("M8 a malformed media count is null", isNull(withField(10, "-")) && isNull(withField(10, "x"))
                && isNull(withField(10, "-1")) && isNull(withField(10, "1234567890")) && isNull(withField(10, "+1")));
        check("M8 a malformed header is null", isNull(L("OK  1", D, "END")) && isNull(L("OK 01", D, "END"))
                && isNull(L("OK -1", "END")) && isNull(L("ok 1", D, "END")));
        check("M8 NONE is null", isNull(L("NONE")));
        check("M8 ERR is null", isNull(L("ERR")));
        check("M8 an empty list is null", isNull(L()));
        check("M8 null is null", isNull(null));

        // M9
        RecMmsPlan.Op withId = op("6869", "1", "5", "0");
        check("M9 a set m_id selects m_id and msg_box only",
                "m_id=? AND msg_box=?".equals(RecMmsPlan.where(withId))
                && Arrays.equals(new String[]{"hi", "1"}, RecMmsPlan.args(withId)));
        RecMmsPlan.Op emptyId = op("x", "2", "5", "-");
        check("M9 an empty m_id is m_id=? with an empty arg",
                "m_id=? AND msg_box=?".equals(RecMmsPlan.where(emptyId))
                && Arrays.equals(new String[]{"", "2"}, RecMmsPlan.args(emptyId)));
        RecMmsPlan.Op nullId = op("-", "1", "1700000000", "0");
        check("M9 a NULL m_id is m_id IS NULL, plus date and date_sent",
                "m_id IS NULL AND msg_box=? AND date=? AND date_sent=?".equals(RecMmsPlan.where(nullId))
                && Arrays.equals(new String[]{"1", "1700000000", "0"}, RecMmsPlan.args(nullId)));
        RecMmsPlan.Op allNull = op("-", "-", "5", "-");
        check("M9 a NULL msg_box and date_sent are IS NULL with no argument",
                "m_id IS NULL AND msg_box IS NULL AND date=? AND date_sent IS NULL".equals(RecMmsPlan.where(allNull))
                && Arrays.equals(new String[]{"5"}, RecMmsPlan.args(allNull)));
        RecMmsPlan.Op nullBox = op("6869", "-", "5", "0");
        check("M9 a NULL msg_box with a set m_id is msg_box IS NULL",
                "m_id=? AND msg_box IS NULL".equals(RecMmsPlan.where(nullBox))
                && Arrays.equals(new String[]{"hi"}, RecMmsPlan.args(nullBox)));
        List<RecMmsPlan.Addr> ad = RecMmsPlan.addrs("137:2b3434,151:x,-:-,151:2b3434");
        check("M9 addrs() decodes each token in order, NULL kept as null, repeats kept", ad.size() == 4
                && addr(ad.get(0), "137", "+44") && addr(ad.get(1), "151", "") && addr(ad.get(2), null, null)
                && addr(ad.get(3), "151", "+44"));
        check("M9 addrs() of . is no addr row", RecMmsPlan.addrs(".").isEmpty());
        List<String> tx = RecMmsPlan.texts("6869,-,x,c3a9,6869");
        check("M9 texts() decodes each part in order, NULL kept as null, repeats kept",
                Arrays.asList("hi", null, "", "é", "hi").equals(tx));
        check("M9 texts() of . is no text part", RecMmsPlan.texts(".").isEmpty());
        check("M9 text(): hex -> UTF-8, x -> empty, - -> null", "+44".equals(RecMmsPlan.text("2b3434"))
                && "".equals(RecMmsPlan.text("x")) && RecMmsPlan.text("-") == null);

        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$J/out" "$J/src/RecMmsPlan.java" "$J/src/MmsCases.java" 2>"$J/javac.err"; then
  no "M0 RecMmsPlan.java and its cases did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  MF=$FAIL
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.MmsCases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "M0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = "$MF" ]; then no "M0 the case run exited $RC with no failed case"; fi
fi

# --- J5: the wiring, in the source -------------------------------------------------------------------------------
echo "== J5 RecCallApply.java and CredentialService.java wiring =="
# body <file> <signature fragment>: the method's lines, from its one signature line to its closing "    }".
body(){
  [ "$(grep -cF -- "$2" "$1")" = 1 ] || { echo "<signature not exactly once: $2>"; return; }
  awk -v sig="$2" 'index($0, sig) { on = 1; print; next } on { print } on && /^    }$/ { exit }' "$1"
}
# bline <text> <exact line>: the line number of the one line in the block that is exactly this text, or 0.
bline(){ local n; n=$(printf '%s\n' "$1" | grep -nxF -- "$2" | cut -d: -f1); [ "$(printf '%s\n' "$n" | grep -c .)" = 1 ] && echo "$n" || echo 0; }
# inorder <what> <n1> <n2> ...: ok when every number is > 0 and each is less than the next.
inorder(){
  local what=$1 prev=0 k; shift
  for k in "$@"; do
    if [ "$k" -le 0 ] || [ "$k" -le "$prev" ]; then no "$what (lines: $*)"; return; fi
    prev=$k
  done
  ok "$what"
}
RUN=$(body "$APPLY" "    static void run(Context ctx) {")
r_get=$(bline "$RUN" '        RecCallPlan.Plan plan = RecCallPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-PLAN\n", 10_000));')
r_null=$(bline "$RUN" '        if (plan == null) return;')
r_grant=$(bline "$RUN" '        TelIngest.ensureCallLogGrant(ctx);')
r_del=$(bline "$RUN" '        for (RecCallPlan.Op o : plan.deletes) {')
r_flg=$(bline "$RUN" '        for (RecCallPlan.Op o : plan.flags) {')
r_ins=$(bline "$RUN" '        for (RecCallPlan.Op o : plan.inserts) {')
r_ops=$(bline "$RUN" '        if (!RecWrite.allowed(ctx, AppOpsManager.OPSTR_READ_CALL_LOG, AppOpsManager.OPSTR_WRITE_CALL_LOG)) {')
r_seen=$(bline "$RUN" '        for (RecCallPlan.Op o : plan.inserts) if (Boolean.TRUE.equals(present(cr, uri, o))) seen++;')
r_done=$(bline "$RUN" '        DaemonSocket.roundTrip("REC-PLAN-DONE\n" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\t" + seen + "\n", 10_000);')
# the last line that closes a loop at the method's own indent, before the done line
r_close=$(printf '%s\n' "$RUN" | awk -v d="$r_done" 'NR < d && /^        }$/ { n = NR } END { print n + 0 }')
inorder "J5 RecCallApply.run reads the plan, returns on null, grants, checks its two ops, then deletes, flags, inserts, looks the inserts up, then REC-PLAN-DONE" \
        "$r_get" "$r_null" "$r_grant" "$r_ops" "$r_del" "$r_flg" "$r_ins" "$r_close" "$r_seen" "$r_done"
n_done=$(grep -c 'roundTrip("REC-PLAN-DONE' "$APPLY")
if [ "$n_done" = 1 ]; then ok "J5 REC-PLAN-DONE is sent from exactly one line"; else no "J5 REC-PLAN-DONE is sent from $n_done lines, not 1"; fi
LOGS=$(grep -F 'android.util.Log' "$APPLY")
if [ "$LOGS" = '        android.util.Log.i("NowhereChooser", "rec call plan: inserted " + ins + ", deleted " + del + ", flagged " + flg' ]; then
  ok "J5 RecCallApply logs one line, its counts only"
else no "J5 RecCallApply logs something other than its one counts line"; fi

TEL=$(awk '/intent.getBooleanExtra\("telingest", false\)\) \{$/ { on = 1 } on { print } on && /return START_NOT_STICKY;/ { exit }' "$CRED")
c_run=$(bline "$TEL" '                    TelIngest.run(this, live);')
c_rec=$(bline "$TEL" '                    if (!live) RecCallApply.run(this);')
c_fin=$(bline "$TEL" '                } finally { finishUnit(); }')
c_try=$(bline "$TEL" '                try {')
inorder "J5 CredentialService runs RecCallApply.run only when not live, after TelIngest.run, inside the try" \
        "$c_try" "$c_run" "$c_rec" "$c_fin"
n_rec=$(grep -c 'RecCallApply\.run(' "$CRED")
if [ "$n_rec" = 1 ]; then ok "J5 CredentialService calls RecCallApply.run once"; else no "J5 CredentialService calls RecCallApply.run on $n_rec lines, not 1"; fi

# --- S5: the SMS wiring, in the source ---------------------------------------------------------------------------
echo "== S5 RecSmsApply.java and CredentialService.java wiring =="
SRUN=$(body "$SAPPLY" "    static void run(Context ctx) {")
s_get=$(bline "$SRUN" '        RecSmsPlan.Plan plan = RecSmsPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-TEXT-PLAN\nsms\n", 10_000));')
s_null=$(bline "$SRUN" '        if (plan == null) return;')
s_gw=$(bline "$SRUN" '        TelIngest.ensureSmsWrite(ctx);')
s_gr=$(bline "$SRUN" '        TelIngest.ensureSmsRead(ctx);')
s_uri=$(bline "$SRUN" '        Uri uri = Telephony.Sms.CONTENT_URI;')
s_del=$(bline "$SRUN" '        for (RecSmsPlan.Op o : plan.deletes) {')
s_flg=$(bline "$SRUN" '        for (RecSmsPlan.Op o : plan.flags) {')
s_ins=$(bline "$SRUN" '        for (RecSmsPlan.Op o : plan.inserts) {')
s_ops=$(bline "$SRUN" '        if (!RecWrite.allowed(ctx, AppOpsManager.OPSTR_READ_SMS, AppOpsManager.OPSTR_WRITE_SMS)) {')
s_seen=$(bline "$SRUN" '        for (RecSmsPlan.Op o : plan.inserts) if (Boolean.TRUE.equals(present(cr, uri, o))) seen++;')
s_done=$(bline "$SRUN" '        DaemonSocket.roundTrip("REC-TEXT-PLAN-DONE\nsms\t" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\t" + seen + "\n", 10_000);')
s_close=$(printf '%s\n' "$SRUN" | awk -v d="$s_done" 'NR < d && /^        }$/ { n = NR } END { print n + 0 }')
inorder "S5 RecSmsApply.run reads the sms plan, returns on null, grants, checks its two ops, then deletes, flags, inserts, looks the inserts up, then REC-TEXT-PLAN-DONE" \
        "$s_get" "$s_null" "$s_gw" "$s_gr" "$s_uri" "$s_ops" "$s_del" "$s_flg" "$s_ins" "$s_close" "$s_seen" "$s_done"
n_sdone=$(grep -c 'roundTrip("REC-TEXT-PLAN-DONE' "$SAPPLY")
n_sget=$(grep -c '("GET-REC-TEXT-PLAN' "$SAPPLY")
n_mms=$(grep -c 'nmms' "$SAPPLY")
if [ "$n_sdone" = 1 ] && [ "$n_sget" = 1 ] && [ "$n_mms" = 0 ]; then
  ok "S5 RecSmsApply asks GET-REC-TEXT-PLAN once, for sms only, and sends REC-TEXT-PLAN-DONE from exactly one line"
else no "S5 RecSmsApply: GET-REC-TEXT-PLAN on $n_sget lines, REC-TEXT-PLAN-DONE on $n_sdone, mms on $n_mms (want 1, 1, 0)"; fi
# The insert loop: from its for line to the method-indent close that ends it.
SINS=$(printf '%s\n' "$SRUN" | awk -v s="$s_ins" 'NR >= s { print } NR > s && /^        }$/ { exit }')
i_look=$(bline "$SINS" '                Boolean present = present(cr, uri, o);')
i_unk=$(bline "$SINS" '                if (present == null) { failed++; continue; }')
i_found=$(bline "$SINS" '                if (present) continue;')
i_cv=$(bline "$SINS" '                ContentValues v = new ContentValues();')
i_ins=$(bline "$SINS" '                if (RecWrite.row(cr.insert(uri, v))) ins++; else failed++;')
inorder "S5 the insert loop looks up before it inserts, and an unknown look-up is a failure" \
        "$i_look" "$i_unk" "$i_found" "$i_cv" "$i_ins"
n_cols=0
for c in 'putInt(v, Telephony.Sms.TYPE, o.type);' 'v.put(Telephony.Sms.ADDRESS, RecSmsPlan.text(o.address));' \
         'putInt(v, Telephony.Sms.DATE, o.date);' 'putInt(v, Telephony.Sms.DATE_SENT, o.dateSent);' \
         'v.put(Telephony.Sms.BODY, RecSmsPlan.text(o.body));' 'putInt(v, Telephony.Sms.READ, o.read);' \
         'putInt(v, Telephony.Sms.SEEN, o.seen);' 'putInt(v, Telephony.Sms.LOCKED, o.locked);'; do
  [ "$(bline "$SINS" "                $c")" -gt "$i_cv" ] && n_cols=$((n_cols+1))
done
if [ "$n_cols" = 8 ]; then ok "S5 the insert writes type, address, date, date_sent, body, read, seen and locked"
else no "S5 the insert writes $n_cols of its eight columns"; fi
PRESENT=$(body "$SAPPLY" "    private static Boolean present(ContentResolver cr, Uri uri, RecSmsPlan.Op o) {")
WANT_PRESENT=$(cat <<'PIN'
    private static Boolean present(ContentResolver cr, Uri uri, RecSmsPlan.Op o) {
        try (Cursor c = cr.query(uri, new String[]{ Telephony.Sms._ID }, RecSmsPlan.where(o), RecSmsPlan.args(o),
                null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)
if [ "$PRESENT" = "$WANT_PRESENT" ]; then ok "S5 present() looks up by where()/args() and answers null when the query does not complete"
else no "S5 present() is not the pinned three-state look-up"; fi
SLOGS=$(grep -F 'android.util.Log' "$SAPPLY")
if [ "$SLOGS" = '        android.util.Log.i("NowhereChooser", "rec sms plan: inserted " + ins + ", deleted " + del + ", flagged " + flg' ]; then
  ok "S5 RecSmsApply logs one line, its counts only"
else no "S5 RecSmsApply logs something other than its one counts line"; fi

s_rec=$(bline "$TEL" '                    if (!live) RecCallApply.run(this);')
s_sms=$(bline "$TEL" '                    if (!live) RecSmsApply.run(this);')
s_between=$(printf '%s\n' "$TEL" | awk -v a="$s_rec" -v b="$s_sms" 'NR > a && NR < b && !/^ *\/\// { n++ } END { print n + 0 }')
if [ "$s_between" = 0 ]; then
  inorder "S5 CredentialService runs RecSmsApply.run only when not live, right after RecCallApply.run, inside the try" \
          "$c_try" "$c_run" "$s_rec" "$s_sms" "$c_fin"
else no "S5 CredentialService runs $s_between statement line(s) between RecCallApply.run and RecSmsApply.run"; fi
n_sms=$(grep -c 'RecSmsApply\.run(' "$CRED")
if [ "$n_sms" = 1 ]; then ok "S5 CredentialService calls RecSmsApply.run once"; else no "S5 CredentialService calls RecSmsApply.run on $n_sms lines, not 1"; fi

# --- RF1-RF9: the call and SMS appliers under javac, against providers that can refuse ---------------------------
# The stand-in ContentResolver is a model of the call-log and Telephony providers. It answers a caller whose app-op is
# refused as Android's ContentProvider does: a query an EMPTY cursor, an insert the uri with /0 at its end, a delete or
# an update 0, and never an exception. Every session whose profile owns no SIM of the phone runs like that (#158 sets
# no_outgoing_calls and no_sms), and on 2026-12-25 the appliers reported "inserted 2, failed 0" there: the agent then
# recorded the two calls as deleted for every phone.
echo "== RecCallApply and RecSmsApply under javac, against providers that can refuse =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src/android/content" "$J/src/android/database" "$J/src/android/net" "$J/src/android/provider" \
         "$J/src/android/os" "$J/src/android/app" "$J/src/android/util" "$J/src/com/nowhere/chooser"
cp "$PLAN" "$APPLY" "$SPLAN" "$SAPPLY" "$RWRITE" "$J/src/com/nowhere/chooser/"
cat > "$J/src/com/nowhere/chooser/TelIngest.java" <<'EOF'
package com.nowhere.chooser;
import android.content.Context;
final class TelIngest {
    static void ensureCallLogGrant(Context ctx) {}
    static void ensureSmsWrite(Context ctx) {}
    static void ensureSmsRead(Context ctx) {}
    /** For an applier that files a merged text under a SIM this session sees: here it sees none. */
    static int recordSub(Context ctx) { return TelSub.NO_SUB; }
}
final class TelSub { static final int NO_SUB = -1; }
EOF
cat > "$J/src/android/net/Uri.java" <<'EOF'
package android.net;
public final class Uri {
    final String s;
    private Uri(String s) { this.s = s; }
    public static Uri parse(String s) { return new Uri(s); }
    @Override public String toString() { return s; }
}
EOF
cat > "$J/src/android/content/ContentUris.java" <<'EOF'
package android.content;
import android.net.Uri;
public final class ContentUris {
    public static long parseId(Uri u) { String s = u.toString(); return Long.parseLong(s.substring(s.lastIndexOf('/') + 1)); }
}
EOF
cat > "$J/src/android/content/ContentValues.java" <<'EOF'
package android.content;
import java.util.LinkedHashMap;
import java.util.Map;
public final class ContentValues {
    public final Map<String, Object> m = new LinkedHashMap<>();
    public ContentValues() {}
    public ContentValues(ContentValues o) { m.putAll(o.m); }
    public void put(String k, String v) { m.put(k, v); }
    public void put(String k, Long v) { m.put(k, v); }
    public void put(String k, Integer v) { m.put(k, v); }
    public void putNull(String k) { m.put(k, null); }
}
EOF
cat > "$J/src/android/os/Process.java" <<'EOF'
package android.os;
public final class Process { public static int myUid() { return 1010123; } }
EOF
cat > "$J/src/android/util/Log.java" <<'EOF'
package android.util;
public final class Log {
    public static final java.util.List<String> lines = new java.util.ArrayList<>();
    public static int i(String t, String m) { lines.add(m); return 0; }
    public static int w(String t, String m, Throwable e) { lines.add(m); return 0; }
}
EOF
cat > "$J/src/android/database/Cursor.java" <<'EOF'
package android.database;
public interface Cursor extends java.io.Closeable {
    boolean moveToFirst();
    int getCount();
    @Override void close();
}
EOF
cat > "$J/src/android/app/AppOpsManager.java" <<'EOF'
package android.app;
public class AppOpsManager {
    public static final int MODE_ALLOWED = 0, MODE_IGNORED = 1, MODE_ERRORED = 2, MODE_DEFAULT = 3;
    public static final String OPSTR_READ_CALL_LOG = "android:read_call_log", OPSTR_WRITE_CALL_LOG = "android:write_call_log",
            OPSTR_READ_SMS = "android:read_sms", OPSTR_WRITE_SMS = "android:write_sms";
    /** The mode the check answers for an op; an op not named is allowed. */
    public static final java.util.Map<String, Integer> modes = new java.util.HashMap<>();
    public int unsafeCheckOpNoThrow(String op, int uid, String pkg) {
        if (uid != android.os.Process.myUid() || !"com.nowhere.chooser".equals(pkg)) return MODE_ERRORED;
        return modes.getOrDefault(op, MODE_ALLOWED);
    }
}
EOF
cat > "$J/src/android/provider/CallLog.java" <<'EOF'
package android.provider;
public final class CallLog {
    public static final class Calls {
        public static final android.net.Uri CONTENT_URI = android.net.Uri.parse("content://call_log/calls");
        public static final String _ID = "_id", NUMBER = "number", DATE = "date", DURATION = "duration", TYPE = "type",
                NEW = "new", IS_READ = "is_read";
    }
}
EOF
cat > "$J/src/android/provider/Telephony.java" <<'EOF'
package android.provider;
public final class Telephony {
    public static final class Sms {
        public static final android.net.Uri CONTENT_URI = android.net.Uri.parse("content://sms");
        public static final String _ID = "_id", TYPE = "type", ADDRESS = "address", DATE = "date", DATE_SENT = "date_sent",
                BODY = "body", READ = "read", SEEN = "seen", LOCKED = "locked";
    }
}
EOF
cat > "$J/src/android/content/ContentResolver.java" <<'EOF'
package android.content;
import android.database.Cursor;
import android.net.Uri;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
/** The tables calls and sms. A row is its columns, each the text the provider stores, or null. */
public class ContentResolver {
    public final Map<String, TreeMap<Long, Map<String, String>>> tables = new TreeMap<>();
    public long next = 100;
    /** The ops Android refuses to this caller, by name. */
    public final Set<String> refused = new HashSet<>();
    /** hide: a row inserted from now on is stored and not shown to this reader. lose: an insert answers an id and stores nothing. */
    public boolean hide, lose;
    /** A delete answers 0 and moves nothing. */
    public boolean stuck;

    public TreeMap<Long, Map<String, String>> table(String t) { return tables.computeIfAbsent(t, k -> new TreeMap<>()); }

    private static String[] path(Uri u) { return u.toString().substring("content://".length()).split("/"); }

    private static String name(Uri u) { return path(u)[0].equals("call_log") ? "calls" : "sms"; }

    /** Before this many more questions to the provider, run this once: a refusal that begins or ends in the middle of a pass. */
    public int in = -1;
    public Runnable then;

    private boolean refused(Uri u, String rw) {
        if (in >= 0 && in-- == 0) then.run();
        return refused.contains("android:" + rw + (path(u)[0].equals("call_log") ? "_call_log" : "_sms"));
    }

    private static boolean match(Map<String, String> r, String sel, String[] args) {
        if (sel == null) return true;
        int a = 0;
        for (String c : sel.split(" AND ")) {
            if (c.endsWith(" IS NULL")) {
                if (r.get(c.substring(0, c.length() - 8)) != null) return false;
            } else if (c.endsWith("=?")) {
                if (!args[a++].equals(r.get(c.substring(0, c.length() - 2)))) return false;
            } else throw new IllegalArgumentException("selection");
        }
        return true;
    }

    public Cursor query(Uri u, String[] proj, String sel, String[] args, String sort) {
        int n = 0;
        if (!refused(u, "read"))
            for (Map.Entry<Long, Map<String, String>> e : table(name(u)).entrySet())
                if (!e.getValue().containsKey("hidden") && match(e.getValue(), sel, args)) n++;
        final int rows = n;
        return new Cursor() {
            public boolean moveToFirst() { return rows > 0; }
            public int getCount() { return rows; }
            public void close() {}
        };
    }

    public Uri insert(Uri u, ContentValues v) {
        String t = name(u);
        if (refused(u, "write")) return Uri.parse(u + "/0");
        Map<String, String> r = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : v.m.entrySet()) r.put(e.getKey(), e.getValue() == null ? null : e.getValue().toString());
        if (hide) r.put("hidden", "1");
        next++;
        if (!lose) table(t).put(next, r);
        return Uri.parse(u + "/" + next);
    }

    public int update(Uri u, ContentValues v, String sel, String[] args) {
        if (refused(u, "write")) return 0;
        int n = 0;
        for (Map.Entry<Long, Map<String, String>> e : table(name(u)).entrySet()) {
            if (!match(e.getValue(), sel, args)) continue;
            for (Map.Entry<String, Object> x : v.m.entrySet())
                e.getValue().put(x.getKey(), x.getValue() == null ? null : x.getValue().toString());
            n++;
        }
        return n;
    }

    public int delete(Uri u, String sel, String[] args) {
        if (refused(u, "write") || stuck) return 0;
        int n = 0;
        for (Iterator<Map.Entry<Long, Map<String, String>>> it = table(name(u)).entrySet().iterator(); it.hasNext(); ) {
            Map.Entry<Long, Map<String, String>> e = it.next();
            if (!match(e.getValue(), sel, args)) continue;
            it.remove();
            n++;
        }
        return n;
    }
}
EOF
cat > "$J/src/android/content/Context.java" <<'EOF'
package android.content;
public class Context {
    public final ContentResolver cr = new ContentResolver();
    public ContentResolver getContentResolver() { return cr; }
    @SuppressWarnings("unchecked")
    public <T> T getSystemService(Class<T> k) { return (T) new android.app.AppOpsManager(); }
    public String getPackageName() { return "com.nowhere.chooser"; }
}
EOF
cat > "$J/src/com/nowhere/chooser/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
import java.util.ArrayList;
import java.util.List;
final class DaemonSocket {
    static List<String> reply;
    static final List<String> sent = new ArrayList<>();
    static List<String> roundTripLinesOrNull(String msg, int cap) { return reply; }
    static String roundTrip(String msg, int cap) { sent.add(msg); return "OK\n"; }
}
EOF
cat > "$J/src/com/nowhere/chooser/RefuseCases.java" <<'EOF'
package com.nowhere.chooser;

import android.app.AppOpsManager;
import android.content.Context;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;

public class RefuseCases {
    static int fails = 0;

    static void check(String label, boolean cond, String got) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label + " -- got " + got); fails++; }
    }

    /** The two kinds: the log line's word, the provider's table, the DONE line's start and the two ops. */
    enum K {
        CALL("call", "calls", "REC-PLAN-DONE\n", AppOpsManager.OPSTR_READ_CALL_LOG, AppOpsManager.OPSTR_WRITE_CALL_LOG),
        SMS("sms", "sms", "REC-TEXT-PLAN-DONE\nsms\t", AppOpsManager.OPSTR_READ_SMS, AppOpsManager.OPSTR_WRITE_SMS);

        final String word, table, done, read, write;

        K(String word, String table, String done, String read, String write) {
            this.word = word; this.table = table; this.done = done; this.read = read; this.write = write;
        }

        void run(Context c) {
            if (this == CALL) RecCallApply.run(c);
            else RecSmsApply.run(c);
        }

        /** One op line for record n; an f carries read (and, for a text, seen) set. */
        String op(char k, int n) {
            String fl = k == 'f' ? "1" : "0";
            if (this == CALL) return k + "\t2b3135\t" + (1000 + n) + "\t5\t1" + (k == 'd' ? "" : "\t0\t" + fl);
            return k + "\t1\t2b3135\t" + (1000 + n) + "\t0\t686f\t" + fl + "\t" + fl + "\t0";
        }

        /** Record n as the provider stores it, unread. */
        Map<String, String> row(int n) {
            if (this == CALL) return cols("number", "+15", "date", "" + (1000 + n), "duration", "5", "type", "1", "new", "0", "is_read", "0");
            return cols("type", "1", "address", "+15", "date", "" + (1000 + n), "date_sent", "0", "body", "ho",
                    "read", "0", "seen", "0", "locked", "0");
        }

        long holds(Context c, int n) {
            return c.cr.table(table).values().stream().filter(r -> ("" + (1000 + n)).equals(r.get("date"))).count();
        }
    }

    static Map<String, String> cols(String... kv) {
        Map<String, String> m = new LinkedHashMap<>();
        for (int i = 0; i < kv.length; i += 2) m.put(kv[i], kv[i + 1]);
        return m;
    }

    /** A session whose provider holds records 1 and 2, with nothing refused. */
    static Context session(K k) {
        AppOpsManager.modes.clear();
        Context c = new Context();
        c.cr.table(k.table).put(1L, k.row(1));
        c.cr.table(k.table).put(2L, k.row(2));
        return c;
    }

    /** Apply a plan of these ops; the DONE line's counts {inserted, deleted, flagged, failed, seen}, seen -1 when the line
     *  has four. Null: not exactly one DONE line of this kind. */
    static int[] apply(K k, Context c, String... ops) {
        String[] r = new String[ops.length + 2];
        r[0] = "OK " + ops.length;
        System.arraycopy(ops, 0, r, 1, ops.length);
        r[r.length - 1] = "END";
        DaemonSocket.reply = Arrays.asList(r);
        DaemonSocket.sent.clear();
        k.run(c);
        if (DaemonSocket.sent.size() != 1 || !DaemonSocket.sent.get(0).startsWith(k.done)) return null;
        String[] f = DaemonSocket.sent.get(0).substring(k.done.length()).trim().split("\t");
        int[] n = {-1, -1, -1, -1, -1};
        for (int i = 0; i < f.length; i++) n[i] = Integer.parseInt(f[i]);
        return n;
    }

    static boolean is(int[] n, int ins, int del, int flg, int failed, int seen) {
        return Arrays.equals(n, new int[]{ins, del, flg, failed, seen});
    }

    static String say(int[] n) {
        return n == null ? "no DONE line" : "ins=" + n[0] + " del=" + n[1] + " flg=" + n[2] + " failed=" + n[3]
                + (n[4] < 0 ? "" : " seen=" + n[4]);
    }

    public static void main(String[] a) {
        for (K k : K.values()) {
            String w = " " + k.word + ": ";
            String[] plan = {k.op('d', 1), k.op('f', 2), k.op('i', 3), k.op('i', 4)};

            // RF1: both ops refused, as in a session whose profile owns no SIM of the phone.
            Context c = session(k);
            c.cr.refused.add(k.read);
            c.cr.refused.add(k.write);
            AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
            AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
            int[] n = apply(k, c, plan);
            check("RF1" + w + "a pass the phone refuses reports every op failed and nothing done", is(n, 0, 0, 0, 4, 0), say(n));
            c = session(k);
            c.cr.refused.add(k.write);
            AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
            n = apply(k, c, plan);
            check("RF1" + w + "a pass whose writes alone are refused reports every op failed", is(n, 0, 0, 0, 4, 0), say(n));

            // RF2: the same refusal, met only by the writes themselves (the op check does not see it).
            c = session(k);
            c.cr.refused.add(k.read);
            c.cr.refused.add(k.write);
            n = apply(k, c, plan);
            check("RF2" + w + "an insert whose answer ends in /0 is failed, not inserted",
                    n != null && n[0] == 0 && n[3] >= 2 && n[4] == 0, say(n));

            // RF3: only the look-up is refused. An empty answer is not "absent": a row already there must not double.
            c = session(k);
            c.cr.refused.add(k.read);
            AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
            n = apply(k, c, k.op('i', 1));
            check("RF3" + w + "a row already there is not inserted again when the look-up is refused",
                    k.holds(c, 1) == 1 && is(n, 0, 0, 0, 1, 0), say(n) + ", copies " + k.holds(c, 1));

            // RF4: the insert answers a row, and no look-up finds it afterwards.
            c = session(k);
            c.cr.hide = true;
            n = apply(k, c, k.op('i', 3));
            check("RF4" + w + "a row stored but not shown to this session is inserted, not failed and not seen", is(n, 1, 0, 0, 0, 0), say(n));
            c = session(k);
            c.cr.lose = true;
            n = apply(k, c, k.op('i', 3));
            check("RF4" + w + "a row that is gone right after its insert is not seen", is(n, 1, 0, 0, 0, 0), say(n));

            // RF5: nothing refused. Everything is done and seen; the same inserts again double nothing and are seen again.
            c = session(k);
            n = apply(k, c, plan);
            Map<String, String> two = c.cr.table(k.table).get(2L);
            check("RF5" + w + "a pass that is allowed does every op and sees every insert", is(n, 2, 1, 1, 0, 2)
                    && k.holds(c, 1) == 0 && k.holds(c, 3) == 1 && k.holds(c, 4) == 1
                    && "1".equals(two.get(k == K.CALL ? "is_read" : "read")), say(n));
            n = apply(k, c, k.op('i', 3), k.op('i', 4));
            check("RF5" + w + "the same inserts again are found, not doubled, and seen", is(n, 0, 0, 0, 0, 2)
                    && k.holds(c, 3) == 1 && k.holds(c, 4) == 1, say(n));

            // RF6: a delete that moves nothing.
            c = session(k);
            c.cr.stuck = true;
            n = apply(k, c, k.op('d', 1));
            check("RF6" + w + "a delete that moves nothing while the row is still there is failed", is(n, 0, 0, 0, 1, 0), say(n));
            n = apply(k, c, k.op('d', 5));
            check("RF6" + w + "a delete of a row that is not there is no failure", is(n, 0, 0, 0, 0, 0), say(n));

            // RF9: the refusal begins in the middle of a pass, before each question to the provider in turn. A delete that did
            // not happen is failed: an empty answer to its look-up means "gone" only while the ops are still allowed.
            for (int at = 0; at < 4; at++) {
                Context b = session(k);
                b.cr.in = at;
                b.cr.then = () -> {
                    b.cr.refused.add(k.read);
                    b.cr.refused.add(k.write);
                    AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
                    AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
                };
                n = apply(k, b, k.op('d', 1), k.op('i', 3));
                boolean still = k.holds(b, 1) == 1, added = k.holds(b, 3) == 1;
                check("RF9" + w + "a delete that a refusal in the middle of the pass stopped is failed (question " + at + ")", n != null
                        && (n[1] == 1) == !still && n[3] == (still ? 1 : 0) + (added ? 0 : 1), say(n) + ", row 1 still there " + still);
                check("RF9" + w + "no insert is called seen that is not there (question " + at + ")", n != null
                        && (added || (n[0] == 0 && n[4] == 0)), say(n) + ", row 3 there " + added);
            }
            // RF9: the refusal ends in the middle: the pass was refused at its start, so nothing is written.
            Context e = session(k);
            e.cr.refused.add(k.read);
            e.cr.refused.add(k.write);
            AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
            AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
            e.cr.in = 0;
            e.cr.then = () -> { e.cr.refused.clear(); AppOpsManager.modes.clear(); };
            n = apply(k, e, k.op('d', 1), k.op('i', 3));
            check("RF9" + w + "a refusal that ends after the pass began: all failed, nothing written", is(n, 0, 0, 0, 2, 0)
                    && k.holds(e, 3) == 0, say(n));
        }

        check("RF8 every log line holds five counts only", !android.util.Log.lines.isEmpty() && android.util.Log.lines.stream().allMatch(
                l -> l.matches("rec (call|sms) plan: inserted [0-9]+, deleted [0-9]+, flagged [0-9]+, failed [0-9]+, seen [0-9]+")),
                "a line of another form");
        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$J/out" $(find "$J/src" -name '*.java') 2>"$J/javac.err"; then
  no "RF0 the two appliers and their model provider did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  EF=$FAIL
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.RefuseCases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "RF0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = "$EF" ]; then no "RF0 the case run exited $RC with no failed case"; fi
fi

# --- C4, C5: the contact wiring, in the source -------------------------------------------------------------------
echo "== C4 RecContactApply.java and C5 CredentialService.java wiring =="
CRUN=$(body "$CAPPLY" "    static void run(Context ctx) {")
k_get=$(bline "$CRUN" '        RecContactPlan.Plan plan = RecContactPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-RECORD-PLAN\ncontact\n", 10_000));')
k_null=$(bline "$CRUN" '        if (plan == null) return;')
k_grant=$(bline "$CRUN" '        if (!grant(ctx, android.Manifest.permission.READ_CONTACTS, android.Manifest.permission.WRITE_CONTACTS)) return;')
k_del=$(bline "$CRUN" '        for (String nid : plan.deletes) {')
k_rep=$(bline "$CRUN" '        for (RecContactPlan.Rec r : plan.replaces) {')
k_ins=$(bline "$CRUN" '        for (RecContactPlan.Rec r : plan.inserts) {')
k_done=$(bline "$CRUN" '        DaemonSocket.roundTrip("REC-RECORD-PLAN-DONE\ncontact\t" + ins + "\t" + rep + "\t" + del + "\t" + failed + "\n", 10_000);')
k_close=$(printf '%s\n' "$CRUN" | awk -v d="$k_done" 'NR < d && /^        }$/ { n = NR } END { print n + 0 }')
inorder "C4 RecContactApply.run asks the contact plan, returns on null, grants, then deletes, replaces, inserts, then REC-RECORD-PLAN-DONE" \
        "$k_get" "$k_null" "$k_grant" "$k_del" "$k_rep" "$k_ins" "$k_close" "$k_done"
n_kdone=$(grep -c 'roundTrip("REC-RECORD-PLAN-DONE' "$CAPPLY")
n_kget=$(grep -c '("GET-REC-RECORD-PLAN' "$CAPPLY")
n_kev=$(grep -c 'nevent' "$CAPPLY")
if [ "$n_kdone" = 1 ] && [ "$n_kget" = 1 ] && [ "$n_kev" = 0 ]; then
  ok "C4 RecContactApply asks GET-REC-RECORD-PLAN once, for contact only, and sends REC-RECORD-PLAN-DONE from exactly one line"
else no "C4 RecContactApply: GET-REC-RECORD-PLAN on $n_kget lines, REC-RECORD-PLAN-DONE on $n_kdone, event on $n_kev (want 1, 1, 0)"; fi
# loopof <run text> <for line number>: the loop, from its for line to the method-indent close that ends it.
loopof(){ printf '%s\n' "$1" | awk -v s="$2" 'NR >= s { print } NR > s && /^        }$/ { exit }'; }
KDEL=$(loopof "$CRUN" "$k_del")
d_find=$(bline "$KDEL" '                Long id = find(cr, nid);')
d_unk=$(bline "$KDEL" '                if (id == null) { failed++; continue; }')
d_abs=$(bline "$KDEL" '                if (id < 0) continue;')
d_rm=$(bline "$KDEL" '                int n = cr.delete(ContentUris.withAppendedId(ContactsContract.RawContacts.CONTENT_URI, id), null, null);')
inorder "C4 the delete loop finds the contact, fails an unknown look-up, skips an absent one, then deletes it" \
        "$d_find" "$d_unk" "$d_abs" "$d_rm"
KREP=$(loopof "$CRUN" "$k_rep")
r_find=$(bline "$KREP" '                Long id = find(cr, r.nid);')
r_abs=$(bline "$KREP" '                if (id == null || id < 0) { failed++; continue; }')
r_read=$(bline "$KREP" '                List<Row> local = readRows(cr, id);')
r_unk=$(bline "$KREP" '                if (local == null) { failed++; continue; }')
r_diff=$(bline "$KREP" '                RecContactPlan.Diff d = RecContactPlan.diff(have, want);')
r_drop=$(bline "$KREP" '                for (int k : d.dropLocal) {')
r_add=$(bline "$KREP" '                for (int k : d.addRecord) {')
r_batch=$(bline "$KREP" '                if (!ops.isEmpty()) cr.applyBatch(ContactsContract.AUTHORITY, ops);')
inorder "C4 the replace loop fails an absent contact, reads its rows, diffs, and writes only the difference in one batch" \
        "$r_find" "$r_abs" "$r_read" "$r_unk" "$r_diff" "$r_drop" "$r_add" "$r_batch"
READ=$(body "$CAPPLY" "    private static List<Row> readRows(ContentResolver cr, long rawId) {")
rd_cells=$(bline "$READ" '                for (int i = 0; i < DATA_COLS.length; i++) r[i] = cell(c, i);')
rd_skip=$(bline "$READ" '                if (RecContactPlan.isPrivate(r[0])) continue;')
rd_add=$(bline "$READ" '                rows.add(new Row(c.getLong(DATA_COLS.length), r));')
inorder "C4 the replace read skips the id and group-membership rows, so a replace keeps them" "$rd_cells" "$rd_skip" "$rd_add"
KINS=$(loopof "$CRUN" "$k_ins")
i_find=$(bline "$KINS" '                Long held = find(cr, r.nid);')
i_unk=$(bline "$KINS" '                if (held == null) { failed++; continue; }')
i_held=$(bline "$KINS" '                if (held >= 0) continue;')
i_an=$(bline "$KINS" '                acct.putNull(ContactsContract.RawContacts.ACCOUNT_NAME);')
i_at=$(bline "$KINS" '                acct.putNull(ContactsContract.RawContacts.ACCOUNT_TYPE);')
i_mime=$(bline "$KINS" '                        .withValue(ContactsContract.Data.MIMETYPE, RecContactPlan.ID_MIME)')
i_nid=$(bline "$KINS" '                        .withValue(ContactsContract.Data.DATA1, RecContactPlan.text(r.nid)).build());')
i_rows=$(bline "$KINS" '                for (String[] w : r.rows) {')
i_batch=$(bline "$KINS" '                cr.applyBatch(ContactsContract.AUTHORITY, ops);')
inorder "C4 the insert loop looks up the nid before it inserts, then writes ACCOUNT_NAME and ACCOUNT_TYPE NULL, the id row and the rows in one batch" \
        "$i_find" "$i_unk" "$i_held" "$i_an" "$i_at" "$i_mime" "$i_nid" "$i_rows" "$i_batch"
FIND=$(body "$CAPPLY" "    private static Long find(ContentResolver cr, String nid) {")
WANT_FIND=$(cat <<'PIN'
    private static Long find(ContentResolver cr, String nid) {
        try {
            List<Long> raws = new ArrayList<>();
            try (Cursor c = cr.query(ContactsContract.Data.CONTENT_URI,
                    new String[]{ContactsContract.Data.RAW_CONTACT_ID},
                    ContactsContract.Data.MIMETYPE + "=? AND " + ContactsContract.Data.DATA1 + "=?",
                    new String[]{RecContactPlan.ID_MIME, RecContactPlan.text(nid)}, null)) {
                if (c == null) return null;
                while (c.moveToNext()) if (!c.isNull(0) && !raws.contains(c.getLong(0))) raws.add(c.getLong(0));
            }
            long hit = -1;
            for (long raw : raws) {
                try (Cursor c = cr.query(ContentUris.withAppendedId(ContactsContract.RawContacts.CONTENT_URI, raw),
                        new String[]{ContactsContract.RawContacts._ID},
                        ContactsContract.RawContacts.ACCOUNT_TYPE + " IS NULL AND " + ContactsContract.RawContacts.DELETED
                                + "=0", null, null)) {
                    if (c == null) return null;
                    if (!c.moveToFirst()) continue;
                    if (hit >= 0) return null;
                    hit = raw;
                }
            }
            return hit;
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)
if [ "$FIND" = "$WANT_FIND" ]; then ok "C4 find() looks up the id row on a local, live raw contact; an incomplete or ambiguous look-up is null"
else no "C4 find() is not the pinned three-state look-up"; fi
VALS=$(body "$CAPPLY" "    private static ContentValues values(String[] w) {")
WANT_VALS=$(cat <<'PIN'
    private static ContentValues values(String[] w) {
        ContentValues v = new ContentValues();
        v.put(ContactsContract.Data.MIMETYPE, RecContactPlan.text(w[0]));
        for (int k = 1; k <= 14; k++) v.put("data" + k, RecContactPlan.text(w[k]));
        v.put(ContactsContract.Data.DATA15, RecContactPlan.blob(w[15]));
        return v;
    }
PIN
)
if [ "$VALS" = "$WANT_VALS" ]; then ok "C4 an inserted row is MIMETYPE and DATA1-DATA14 as text, DATA15 as a blob"
else no "C4 values() is not the pinned row writer"; fi
KLOGS=$(grep -F 'android.util.Log' "$CAPPLY")
if [ "$KLOGS" = '        android.util.Log.i("NowhereChooser", "rec contact plan: inserted " + ins + ", replaced " + rep + ", deleted " + del' ]; then
  ok "C4 RecContactApply logs one line, its four counts only"
else no "C4 RecContactApply logs something other than its one counts line"; fi

c_mint=$(bline "$TEL" '                    if (!live) RecMintApply.run(this);')
c_con=$(bline "$TEL" '                    if (!live) RecContactApply.run(this);')
c_between=$(printf '%s\n' "$TEL" | awk -v a="$c_mint" -v b="$c_con" 'NR > a && NR < b && !/^ *\/\// { n++ } END { print n + 0 }')
if [ "$c_between" = 0 ]; then
  inorder "C5 CredentialService runs RecContactApply.run only when not live, right after RecMintApply.run, inside the try" \
          "$c_try" "$c_run" "$c_mint" "$c_con" "$c_fin"
else no "C5 CredentialService runs $c_between statement line(s) between RecMintApply.run and RecContactApply.run"; fi
n_con=$(grep -c 'RecContactApply\.run(' "$CRED")
if [ "$n_con" = 1 ]; then ok "C5 CredentialService calls RecContactApply.run once"; else no "C5 CredentialService calls RecContactApply.run on $n_con lines, not 1"; fi

# --- E4-E5: the event wiring, in the source ----------------------------------------------------------------------
echo "== E4 RecEventApply.java and E5 CredentialService.java wiring =="
ERUN=$(body "$EAPPLY" "    static void run(Context ctx) {")
e_get=$(bline "$ERUN" '        RecEventPlan.Plan plan = RecEventPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-RECORD-PLAN\nevent\n", 10_000));')
e_null=$(bline "$ERUN" '        if (plan == null) return;')
e_user=$(bline "$ERUN" '        if (android.os.UserHandle.myUserId() == 0) return;')
e_grant=$(bline "$ERUN" '        if (!grant(ctx, android.Manifest.permission.READ_CALENDAR, android.Manifest.permission.WRITE_CALENDAR)) {')
e_del=$(bline "$ERUN" '        for (RecEventPlan.Op o : plan.deletes) {')
e_rep=$(bline "$ERUN" '        for (RecEventPlan.Op o : plan.replaces) {')
e_ins=$(bline "$ERUN" '        for (RecEventPlan.Op o : plan.inserts) {')
e_done=$(bline "$ERUN" '        DaemonSocket.roundTrip("REC-RECORD-PLAN-DONE\nevent\t" + ins + "\t" + rep + "\t" + del + "\t" + failed + "\n", 10_000);')
e_close=$(printf '%s\n' "$ERUN" | awk -v d="$e_done" 'NR < d && /^        }$/ { n = NR } END { print n + 0 }')
inorder "E4 RecEventApply.run reads the event plan, returns on null, grants, then deletes, replaces, inserts, then REC-RECORD-PLAN-DONE" \
        "$e_get" "$e_null" "$e_user" "$e_grant" "$e_del" "$e_rep" "$e_ins" "$e_close" "$e_done"
n_edone=$(grep -c 'roundTrip("REC-RECORD-PLAN-DONE' "$EAPPLY")
n_eget=$(grep -c '("GET-REC-RECORD-PLAN' "$EAPPLY")
n_econ=$(grep -c 'ncontact' "$EAPPLY")
if [ "$n_edone" = 1 ] && [ "$n_eget" = 1 ] && [ "$n_econ" = 0 ]; then
  ok "E4 RecEventApply asks GET-REC-RECORD-PLAN once, for event only, and sends REC-RECORD-PLAN-DONE from exactly one line"
else no "E4 RecEventApply: GET-REC-RECORD-PLAN on $n_eget lines, REC-RECORD-PLAN-DONE on $n_edone, the contact kind on $n_econ (want 1, 1, 0)"; fi
# Each loop: from its for line to the method-indent close that ends it.
loop(){ printf '%s\n' "$ERUN" | awk -v s="$1" 'NR >= s { print } NR > s && /^        }$/ { exit }'; }
EDEL=$(loop "$e_del"); EREP=$(loop "$e_rep"); EINS=$(loop "$e_ins")
d_find=$(bline "$EDEL" '                Long id = find(cr, o.uid);')
d_unk=$(bline "$EDEL" '                if (id == null) { failed++; continue; }')
d_abs=$(bline "$EDEL" '                if (id < 0) continue;')
d_del=$(bline "$EDEL" '                if (cr.delete(eventUri(id), null, null) > 0) del++; else failed++;')
inorder "E4 the delete loop finds the local event (an unknown look-up is a failure) and deletes it by its URI" \
        "$d_find" "$d_unk" "$d_abs" "$d_del"
p_find=$(bline "$EREP" '                Long id = find(cr, o.uid);')
p_miss=$(bline "$EREP" '                if (id == null || id < 0) { failed++; continue; }')
p_b=$(bline "$EREP" '                ArrayList<ContentProviderOperation> b = new ArrayList<>();')
p_upd=$(bline "$EREP" '                b.add(ContentProviderOperation.newUpdate(eventUri(id)).withValues(content(o)).withExpectedCount(1).build());')
p_drem=$(bline "$EREP" '                b.add(ContentProviderOperation.newDelete(CalendarContract.Reminders.CONTENT_URI)')
p_datt=$(bline "$EREP" '                b.add(ContentProviderOperation.newDelete(CalendarContract.Attendees.CONTENT_URI)')
p_kids=$(bline "$EREP" '                children(b, id, o);')
p_apply=$(bline "$EREP" '                cr.applyBatch(CalendarContract.AUTHORITY, b);')
p_count=$(bline "$EREP" '                rep++;')
inorder "E4 the replace loop needs the local event, then updates it by its URI with no selection and replaces its children in one batch" \
        "$p_find" "$p_miss" "$p_b" "$p_upd" "$p_drem" "$p_datt" "$p_kids" "$p_apply" "$p_count"
i_find=$(bline "$EINS" '                Long id = find(cr, o.uid);')
i_unk=$(bline "$EINS" '                if (id == null) { failed++; continue; }')
i_held=$(bline "$EINS" '                if (id >= 0) continue;')
i_cal=$(bline "$EINS" '                Long cal = localCalendar(cr);')
i_nocal=$(bline "$EINS" '                if (cal == null) { failed++; continue; }')
i_calid=$(bline "$EINS" '                v.put(CalendarContract.Events.CALENDAR_ID, cal);')
i_uid=$(bline "$EINS" '                v.put(CalendarContract.Events.UID_2445, RecEventPlan.text(o.uid));')
i_put=$(bline "$EINS" '                b.add(ContentProviderOperation.newInsert(CalendarContract.Events.CONTENT_URI).withValues(v).build());')
i_kids=$(bline "$EINS" '                children(b, -1, o);')
i_apply=$(bline "$EINS" '                cr.applyBatch(CalendarContract.AUTHORITY, b);')
i_count=$(bline "$EINS" '                ins++;')
inorder "E4 the insert loop looks up before it inserts, skips a held UID, and inserts only into the LOCAL calendar, in one batch with its children" \
        "$i_find" "$i_unk" "$i_held" "$i_cal" "$i_nocal" "$i_calid" "$i_uid" "$i_put" "$i_kids" "$i_apply" "$i_count"
n_ewrite=$(grep -cE 'cr\.(insert|update|delete)\(' "$EAPPLY")
n_ebatch=$(grep -cE 'cr\.applyBatch\(' "$EAPPLY")
if [ "$n_ewrite" = 1 ] && [ "$n_ebatch" = 2 ]; then ok "E4 RecEventApply writes the provider from its three pinned sites only (one delete, two batches)"
else no "E4 RecEventApply writes the provider from $n_ewrite direct and $n_ebatch batch sites, not 1 and 2"; fi
FIND=$(body "$EAPPLY" "    private static Long find(ContentResolver cr, String uid) {")
WANT_FIND=$(cat <<'PIN'
    private static Long find(ContentResolver cr, String uid) {
        try (Cursor c = cr.query(CalendarContract.Events.CONTENT_URI,
                new String[]{CalendarContract.Events._ID, CalendarContract.Events.ACCOUNT_TYPE},
                CalendarContract.Events.UID_2445 + "=? AND " + CalendarContract.Events.DELETED + "=0 AND "
                        + CalendarContract.Events.ACCOUNT_TYPE + "=?",
                new String[]{RecEventPlan.text(uid), CalendarContract.ACCOUNT_TYPE_LOCAL},
                CalendarContract.Events._ID + " ASC")) {
            if (c == null) return null;
            while (c.moveToNext()) {
                if (CalendarContract.ACCOUNT_TYPE_LOCAL.equals(c.getString(1))) return c.getLong(0);
            }
            return -1L;
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)
if [ "$FIND" = "$WANT_FIND" ]; then ok "E4 find() looks up a UID among LOCAL calendars only, deleted 0, and answers null when it does not complete"
else no "E4 find() is not the pinned LOCAL-only three-state look-up"; fi
LCAL=$(body "$EAPPLY" "    private static Long localCalendar(ContentResolver cr) {")
WANT_LCAL=$(cat <<'PIN'
    private static Long localCalendar(ContentResolver cr) {
        try (Cursor c = cr.query(CalendarContract.Calendars.CONTENT_URI,
                new String[]{CalendarContract.Calendars._ID, CalendarContract.Calendars.ACCOUNT_TYPE},
                CalendarContract.Calendars.ACCOUNT_TYPE + "=?", new String[]{CalendarContract.ACCOUNT_TYPE_LOCAL},
                CalendarContract.Calendars._ID + " ASC")) {
            if (c == null) return null;
            while (c.moveToNext()) {
                if (CalendarContract.ACCOUNT_TYPE_LOCAL.equals(c.getString(1))) return c.getLong(0);
            }
            return null;
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)
if [ "$LCAL" = "$WANT_LCAL" ]; then ok "E4 localCalendar() is the LOCAL calendar with the lowest _ID, null when there is none"
else no "E4 localCalendar() is not the pinned lowest-LOCAL-calendar look-up"; fi
ELOGS=$(grep -F 'android.util.Log' "$EAPPLY")
if [ "$ELOGS" = '        android.util.Log.i("NowhereChooser", "rec event plan: inserted " + ins + ", replaced " + rep + ", deleted " + del' ]; then
  ok "E4 RecEventApply logs one line, its four counts only"
else no "E4 RecEventApply logs something other than its one counts line"; fi

e_mint=$(bline "$TEL" '                    if (!live) RecMintApply.run(this);')
e_ev=$(bline "$TEL" '                    if (!live) RecEventApply.run(this);')
inorder "E5 CredentialService runs RecEventApply.run only when not live, after RecMintApply.run, inside the try" \
        "$c_try" "$c_run" "$e_mint" "$e_ev" "$c_fin"
n_ev=$(grep -c 'RecEventApply\.run(' "$CRED")
if [ "$n_ev" = 1 ]; then ok "E5 CredentialService calls RecEventApply.run once"; else no "E5 CredentialService calls RecEventApply.run on $n_ev lines, not 1"; fi

# --- M10: the MMS wiring, in the source -------------------------------------------------------------------------
echo "== M10 RecMmsApply.java wiring =="
MRUN=$(body "$MAPPLY" "    static void run(Context ctx) {")
m_get=$(bline "$MRUN" '        RecMmsPlan.Plan plan = RecMmsPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-TEXT-PLAN\nmms\n", 10_000));')
m_null=$(bline "$MRUN" '        if (plan == null) return;')
m_gw=$(bline "$MRUN" '        TelIngest.ensureSmsWrite(ctx);')
m_gr=$(bline "$MRUN" '        TelIngest.ensureSmsRead(ctx);')
m_uri=$(bline "$MRUN" '        Uri uri = Telephony.Mms.CONTENT_URI;')
m_del=$(bline "$MRUN" '        for (RecMmsPlan.Op o : plan.deletes) {')
m_flg=$(bline "$MRUN" '        for (RecMmsPlan.Op o : plan.flags) {')
m_ins=$(bline "$MRUN" '        for (RecMmsPlan.Op o : plan.inserts) {')
m_ops=$(bline "$MRUN" '        if (!allowed(ctx)) {')
m_seen=$(bline "$MRUN" '        for (RecMmsPlan.Op o : plan.inserts) if (Boolean.TRUE.equals(present(cr, uri, o))) seen++;')
m_done=$(bline "$MRUN" '        DaemonSocket.roundTrip("REC-TEXT-PLAN-DONE\nmms\t" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\t" + seen + "\n", 10_000);')
m_close=$(printf '%s\n' "$MRUN" | awk -v d="$m_done" 'NR < d && /^        }$/ { n = NR } END { print n + 0 }')
inorder "M10 RecMmsApply.run reads the mms plan, returns on null, grants, checks its two ops, then deletes, flags, inserts, looks the inserts up, then REC-TEXT-PLAN-DONE" \
        "$m_get" "$m_null" "$m_gw" "$m_gr" "$m_uri" "$m_ops" "$m_del" "$m_flg" "$m_ins" "$m_close" "$m_seen" "$m_done"
n_mdone=$(grep -c 'roundTrip("REC-TEXT-PLAN-DONE' "$MAPPLY")
n_mget=$(grep -c '("GET-REC-TEXT-PLAN' "$MAPPLY")
n_msms=$(grep -c 'nsms' "$MAPPLY")
if [ "$n_mdone" = 1 ] && [ "$n_mget" = 1 ] && [ "$n_msms" = 0 ]; then
  ok "M10 RecMmsApply asks GET-REC-TEXT-PLAN once, for mms only, and sends REC-TEXT-PLAN-DONE from exactly one line"
else no "M10 RecMmsApply: GET-REC-TEXT-PLAN on $n_mget lines, REC-TEXT-PLAN-DONE on $n_mdone, sms on $n_msms (want 1, 1, 0)"; fi
# The delete loop: from its for line to the method-indent close that ends it.
MDEL=$(printf '%s\n' "$MRUN" | awk -v s="$m_del" 'NR >= s { print } NR > s && /^        }$/ { exit }')
d_nul=$(bline "$MDEL" '                if (RecMmsPlan.text(o.mId) == null) {')
d_cnt=$(bline "$MDEL" '                    int n = count(cr, uri, o);')
d_many=$(bline "$MDEL" '                    if (n < 0 || n > 1) { failed++; continue; }')
d_none=$(bline "$MDEL" '                    if (n == 0) continue;')
d_del=$(bline "$MDEL" '                int n = cr.delete(uri, RecMmsPlan.where(o), RecMmsPlan.args(o));')
d_told=$(bline "$MDEL" '                if (n > 0) del += n; else if (!Boolean.FALSE.equals(present(cr, uri, o)) || !allowed(ctx)) failed++;')
inorder "M10 a NULL-m_id delete is counted first, and more than one match (or no count) is a failure, not a delete" \
        "$d_nul" "$d_cnt" "$d_many" "$d_none" "$d_del" "$d_told"
COUNT=$(body "$MAPPLY" "    private static int count(ContentResolver cr, Uri uri, RecMmsPlan.Op o) {")
WANT_COUNT=$(cat <<'PIN'
    private static int count(ContentResolver cr, Uri uri, RecMmsPlan.Op o) {
        try (Cursor c = cr.query(uri, new String[]{ Telephony.Mms._ID }, RecMmsPlan.where(o), RecMmsPlan.args(o),
                null)) {
            return c == null ? -1 : c.getCount();
        } catch (Throwable t) {
            return -1;
        }
    }
PIN
)
if [ "$COUNT" = "$WANT_COUNT" ]; then ok "M10 count() counts by where()/args() and answers -1 when the query does not complete"
else no "M10 count() is not the pinned look-up"; fi
# The flag loop writes read, seen and locked only.
MFLG=$(printf '%s\n' "$MRUN" | awk -v s="$m_flg" 'NR >= s { print } NR > s && /^        }$/ { exit }')
n_fcols=$(printf '%s\n' "$MFLG" | grep -c 'putInt(v, ')
f_r=$(bline "$MFLG" '                putInt(v, "read", o.read);')
f_s=$(bline "$MFLG" '                putInt(v, "seen", o.seen);')
f_l=$(bline "$MFLG" '                putInt(v, "locked", o.locked);')
f_u=$(bline "$MFLG" '                flg += cr.update(uri, v, RecMmsPlan.where(o), RecMmsPlan.args(o));')
if [ "$n_fcols" = 3 ]; then inorder "M10 the flag loop writes read, seen and locked only, then updates by where()/args()" "$f_r" "$f_s" "$f_l" "$f_u"
else no "M10 the flag loop writes $n_fcols columns, not 3"; fi
# The insert loop.
MINS=$(printf '%s\n' "$MRUN" | awk -v s="$m_ins" 'NR >= s { print } NR > s && /^        }$/ { exit }')
i_made=$(bline "$MINS" '            Uri made = null;')
i_media=$(bline "$MINS" '                if (!"0".equals(o.media)) { failed++; continue; }')
i_look=$(bline "$MINS" '                Boolean present = present(cr, uri, o);')
i_unk=$(bline "$MINS" '                if (present == null) { failed++; continue; }')
i_half=$(bline "$MINS" '                long id = present ? unfinished(cr, uri, o) : -1;')
i_found=$(bline "$MINS" '                if (present && id < 0) continue;')
i_text=$(bline "$MINS" '                if (!parts(ctx, cr, o)) { failed++; continue; }')
i_pdu=$(bline "$MINS" '                    made = cr.insert(uri, pdu(ctx, o));')
i_nopdu=$(bline "$MINS" '                    if (!TelIngest.stored(made)) { made = null; failed++; continue; }')
i_kids=$(bline "$MINS" '                if (!finish(cr, id, o)) { failed++; continue; }')
i_keep=$(bline "$MINS" '                made = null;')
i_fin=$(bline "$MINS" '            } finally {')
i_drop=$(bline "$MINS" '                if (made != null) drop(cr, made);')
inorder "M10 the insert loop skips a media MMS, looks up before it inserts (an unknown look-up is a failure), then writes the text parts, the pdu, its addresses and the move of its parts" \
        "$i_made" "$i_media" "$i_look" "$i_unk" "$i_half" "$i_found" "$i_text" "$i_pdu" "$i_nopdu" "$i_kids" "$i_keep" "$i_fin" "$i_drop"
PRESENTM=$(body "$MAPPLY" "    private static Boolean present(ContentResolver cr, Uri uri, RecMmsPlan.Op o) {")
WANT_PRESENTM=$(cat <<'PIN'
    private static Boolean present(ContentResolver cr, Uri uri, RecMmsPlan.Op o) {
        try (Cursor c = cr.query(uri, new String[]{ Telephony.Mms._ID }, RecMmsPlan.where(o), RecMmsPlan.args(o),
                null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }
PIN
)
if [ "$PRESENTM" = "$WANT_PRESENTM" ]; then ok "M10 present() looks up by where()/args() and answers null when the query does not complete"
else no "M10 present() is not the pinned three-state look-up"; fi
DROP=$(body "$MAPPLY" "    private static void drop(ContentResolver cr, Uri made) {")
if [ "$(printf '%s\n' "$DROP" | sed -n 2p)" = '        try { cr.delete(made, null, null); } catch (Throwable ignore) {}' ]; then
  ok "M10 drop() deletes the inserted pdu row"
else no "M10 drop() does not delete the inserted pdu row"; fi
# The parts: one text/plain part a text under the waiting id; then finish(): the addr rows, and the move of the parts last.
PARTS=$(body "$MAPPLY" "    private static boolean parts(Context ctx, ContentResolver cr, RecMmsPlan.Op o) {")
p_old=$(bline "$PARTS" '        cr.delete(WAITING_PARTS, null, null); // left by a pass that ended in the middle')
p_bytes=$(bline "$PARTS" '            byte[] bytes = t == null ? new byte[0] : t.getBytes(java.nio.charset.StandardCharsets.UTF_8);')
p_part=$(bline "$PARTS" '            if (!TelIngest.insertMmsPart(ctx, WAITING, k, "text/plain", "", bytes, TelSub.NO_SUB)) return false;')
p_null=$(bline "$PARTS" '            if (t == null && !nullText(cr, k)) return false;')
p_ok=$(bline "$PARTS" '        return true;')
inorder "M10 a failed part write answers false; each text is one text/plain part with an empty name, non-null bytes and no sub (TelSub.NO_SUB), under the waiting id" \
        "$p_old" "$p_bytes" "$p_part" "$p_null" "$p_ok"
KIDS=$(body "$MAPPLY" "    private static boolean finish(ContentResolver cr, long id, RecMmsPlan.Op o) {")
k_old=$(bline "$KIDS" '        cr.delete(addrUri, null, null); // left by a pass that ended in the middle')
k_cs=$(bline "$KIDS" '            v.put("charset", 106);')
k_addr=$(bline "$KIDS" '            if (!TelIngest.stored(cr.insert(addrUri, v))) return false;')
k_move=$(bline "$KIDS" '        return cr.update(WAITING_PARTS, v, null, null) == want;')
inorder "M10 a failed addr write or move answers false, so the pdu row is deleted; the parts move to the pdu last" \
        "$k_old" "$k_cs" "$k_addr" "$k_move"
n_parts=$(grep -c 'insertMmsPart(' "$MAPPLY")
if [ "$n_parts" = 1 ]; then ok "M10 RecMmsApply writes its parts through one insertMmsPart call"; else no "M10 RecMmsApply calls insertMmsPart on $n_parts lines, not 1"; fi
NULLT=$(body "$MAPPLY" "    private static boolean nullText(ContentResolver cr, int k) {")
WANT_NULLT=$(cat <<'PIN'
    private static boolean nullText(ContentResolver cr, int k) {
        ContentValues v = new ContentValues();
        v.putNull("text");
        return cr.update(WAITING_PARTS, v, "seq=?", new String[]{ String.valueOf(k) }) == 1;
    }
PIN
)
if [ "$NULLT" = "$WANT_NULLT" ]; then ok "M10 a NULL text is set back to NULL on exactly one part row"
else no "M10 nullText() is not the pinned one-row update"; fi
# The pdu row: the seven scalar wire columns and the text-only MMS values deliverMms sets.
PDU=$(body "$MAPPLY" "    private static ContentValues pdu(Context ctx, RecMmsPlan.Op o) {")
n_pcols=0
for c in 'v.put("m_id", RecMmsPlan.text(o.mId));' 'putInt(v, "msg_box", o.msgBox);' 'putInt(v, "date", o.date);' \
         'putInt(v, "date_sent", o.dateSent);' 'putInt(v, "read", o.read);' 'putInt(v, "seen", o.seen);' \
         'putInt(v, "locked", o.locked);' 'v.put("ct_t", "application/vnd.wap.multipart.related");' \
         'v.put("text_only", 1);'; do
  [ "$(bline "$PDU" "        $c")" -gt 0 ] && n_pcols=$((n_pcols+1))
done
case "$PDU" in *'        v.put("m_type", 132);'*) n_pcols=$((n_pcols+1)) ;; esac
if [ "$n_pcols" = 10 ]; then ok "M10 the pdu row holds the seven wire columns, m_type 132, multipart/related and text_only 1"
else no "M10 the pdu row holds $n_pcols of its ten columns"; fi
MLOGS=$(grep -F 'android.util.Log' "$MAPPLY")
if [ "$MLOGS" = '        android.util.Log.i("NowhereChooser", "rec mms plan: inserted " + ins + ", deleted " + del + ", flagged " + flg' ]; then
  ok "M10 RecMmsApply logs one line, its counts only"
else no "M10 RecMmsApply logs something other than its one counts line"; fi
n_tsig=$(grep -cxF '    static boolean insertMmsPart(Context ctx, long mid, int seq, String ct, String name, byte[] data, int sub) {' "$TELI")
if [ "$n_tsig" = 1 ]; then ok "M10 TelIngest.insertMmsPart is package-private, with the seven-parameter signature RecMmsApply calls"
else no "M10 TelIngest.insertMmsPart is not the package-private method RecMmsApply calls"; fi

# --- RF1-RF10: the MMS applier under javac, against a provider that can refuse or stop ---------------------------
# The stand-in ContentResolver is a model of the MMS provider. It answers a caller whose app-op is
# refused as Android's ContentProvider does: a query an EMPTY cursor, an insert the uri with /0 at its end, a delete or
# an update 0, and never an exception. Every session whose profile owns no SIM of the phone runs like that (#158 sets
# no_outgoing_calls and no_sms). TelIngest's part writers and its test of an insert's
# answer are the shipped text, cut by name.
echo "== RecMmsApply under javac, against a provider that can refuse or stop =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src/android/content" "$J/src/android/database" "$J/src/android/net" "$J/src/android/provider" \
         "$J/src/android/os" "$J/src/android/app" "$J/src/android/util" "$J/src/com/nowhere/chooser"
cp "$MPLAN" "$MAPPLY" "$J/src/com/nowhere/chooser/"
{
  cat <<'EOF'
package com.nowhere.chooser;
import android.content.ContentValues;
import android.content.Context;
import android.net.Uri;
final class TelIngest {
    static void ensureSmsWrite(Context ctx) {}
    static void ensureSmsRead(Context ctx) {}
    /** For an applier that files a merged message under a SIM this session sees: here it sees none. */
    static int recordSub(Context ctx) { return TelSub.NO_SUB; }
EOF
  body "$TELI" "    static boolean insertMmsPart(Context ctx, long mid, int seq, String ct, String name, byte[] data, int sub) {"
  body "$TELI" "    static boolean stored(Uri u) {"
  body "$TELI" "    private static Uri insertChild(Context ctx, Uri uri, ContentValues v, int sub) {"
  echo "}"
} > "$J/src/com/nowhere/chooser/TelIngest.java"
cat > "$J/src/com/nowhere/chooser/Helpers.java" <<'EOF'
package com.nowhere.chooser;
final class TelSub { static final int NO_SUB = -1; }
final class MmsText { static boolean storedAsText(String ct) { return ct.startsWith("text/"); } }
final class MmsIngestPlan { static boolean tagChildren(int sub) { return sub >= 0; } }
EOF
cat > "$J/src/android/net/Uri.java" <<'EOF'
package android.net;
public final class Uri {
    final String s;
    private Uri(String s) { this.s = s; }
    public static Uri parse(String s) { return new Uri(s); }
    @Override public String toString() { return s; }
}
EOF
cat > "$J/src/android/content/ContentUris.java" <<'EOF'
package android.content;
import android.net.Uri;
public final class ContentUris {
    public static long parseId(Uri u) { String s = u.toString(); return Long.parseLong(s.substring(s.lastIndexOf('/') + 1)); }
}
EOF
cat > "$J/src/android/content/ContentValues.java" <<'EOF'
package android.content;
import java.util.LinkedHashMap;
import java.util.Map;
public final class ContentValues {
    public final Map<String, Object> m = new LinkedHashMap<>();
    public ContentValues() {}
    public ContentValues(ContentValues o) { m.putAll(o.m); }
    public void put(String k, String v) { m.put(k, v); }
    public void put(String k, Long v) { m.put(k, v); }
    public void put(String k, Integer v) { m.put(k, v); }
    public void putNull(String k) { m.put(k, null); }
}
EOF
cat > "$J/src/android/os/Process.java" <<'EOF'
package android.os;
public final class Process { public static int myUid() { return 1010123; } }
EOF
cat > "$J/src/android/util/Log.java" <<'EOF'
package android.util;
public final class Log {
    public static final java.util.List<String> lines = new java.util.ArrayList<>();
    public static int i(String t, String m) { lines.add(m); return 0; }
    public static int w(String t, String m, Throwable e) { lines.add(m); return 0; }
}
EOF
cat > "$J/src/android/database/Cursor.java" <<'EOF'
package android.database;
public interface Cursor extends java.io.Closeable {
    boolean moveToFirst();
    int getCount();
    long getLong(int col);
    @Override void close();
}
EOF
cat > "$J/src/android/app/AppOpsManager.java" <<'EOF'
package android.app;
public class AppOpsManager {
    public static final int MODE_ALLOWED = 0, MODE_IGNORED = 1, MODE_ERRORED = 2, MODE_DEFAULT = 3;
    public static final String OPSTR_READ_CALL_LOG = "android:read_call_log", OPSTR_WRITE_CALL_LOG = "android:write_call_log",
            OPSTR_READ_SMS = "android:read_sms", OPSTR_WRITE_SMS = "android:write_sms";
    /** The mode the check answers for an op; an op not named is allowed. */
    public static final java.util.Map<String, Integer> modes = new java.util.HashMap<>();
    public int unsafeCheckOpNoThrow(String op, int uid, String pkg) {
        if (uid != android.os.Process.myUid() || !"com.nowhere.chooser".equals(pkg)) return MODE_ERRORED;
        return modes.getOrDefault(op, MODE_ALLOWED);
    }
}
EOF
cat > "$J/src/android/provider/Telephony.java" <<'EOF'
package android.provider;
public final class Telephony {
    public static final class Mms {
        public static final android.net.Uri CONTENT_URI = android.net.Uri.parse("content://mms");
        public static final String _ID = "_id";
    }
    public static final class Threads {
        public static long getOrCreateThreadId(android.content.Context c, java.util.Set<String> r) { return 7; }
    }
}
EOF
cat > "$J/src/android/content/ContentResolver.java" <<'EOF'
package android.content;
import android.database.Cursor;
import android.net.Uri;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
/** The tables pdu, addr and part. A row is its columns, each the text the provider stores, or null. */
public class ContentResolver {
    public final Map<String, TreeMap<Long, Map<String, String>>> tables = new TreeMap<>();
    public long next = 100;
    /** The ops Android refuses to this caller, by name. */
    public final Set<String> refused = new HashSet<>();
    /** A table every insert into which is refused, whatever the ops say. */
    public String refuseInto;
    /** A row inserted from now on is stored and not shown to this reader. */
    public boolean hide;
    /** A delete answers 0 and moves nothing. */
    public boolean stuck;

    public TreeMap<Long, Map<String, String>> table(String t) { return tables.computeIfAbsent(t, k -> new TreeMap<>()); }

    private static String[] path(Uri u) { return u.toString().substring("content://".length()).split("/"); }

    private static String name(Uri u) {
        String[] p = path(u);
        return p.length < 3 ? "pdu" : p[2];
    }

    /** The row id in content://mms/N, or the message id in content://mms/N/addr and /part. */
    private static String id(Uri u) { String[] p = path(u); return p.length > 1 ? p[1] : null; }

    /** Before this many more questions to the provider, run this once: a refusal that begins or ends in the middle of a pass. */
    public int in = -1;
    public Runnable then;
    /** The app was stopped: nothing it asks after that happens. */
    public boolean dead;

    private boolean refused(Uri u, String rw) {
        if (in >= 0 && in-- == 0) then.run();
        if (dead) throw new IllegalStateException("the app was stopped");
        return refused.contains("android:" + rw + "_sms");
    }

    private static boolean match(Uri u, long rowId, Map<String, String> r, String sel, String[] args) {
        String t = name(u), id = id(u);
        if (id != null && t.equals("pdu") && !id.equals(Long.toString(rowId))) return false;
        if (id != null && t.equals("addr") && !id.equals(r.get("msg_id"))) return false;
        if (id != null && t.equals("part") && !id.equals(r.get("mid"))) return false;
        if (sel == null) return true;
        int a = 0;
        for (String c : sel.split(" AND ")) {
            if (c.endsWith(" IS NULL")) {
                if (r.get(c.substring(0, c.length() - 8)) != null) return false;
            } else if (c.endsWith("=?")) {
                if (!args[a++].equals(r.get(c.substring(0, c.length() - 2)))) return false;
            } else throw new IllegalArgumentException("selection");
        }
        return true;
    }

    public Cursor query(Uri u, String[] proj, String sel, String[] args, String sort) {
        int n = 0;
        long first = -1;
        if (!refused(u, "read"))
            for (Map.Entry<Long, Map<String, String>> e : table(name(u)).entrySet())
                if (!e.getValue().containsKey("hidden") && match(u, e.getKey(), e.getValue(), sel, args) && n++ == 0) first = e.getKey();
        final int rows = n;
        final long id0 = first;
        return new Cursor() {
            public boolean moveToFirst() { return rows > 0; }
            public int getCount() { return rows; }
            public long getLong(int col) { return id0; }
            public void close() {}
        };
    }

    public Uri insert(Uri u, ContentValues v) {
        String t = name(u);
        if (refused(u, "write") || t.equals(refuseInto)) return Uri.parse(u + "/0");
        Map<String, String> r = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : v.m.entrySet()) r.put(e.getKey(), e.getValue() == null ? null : e.getValue().toString());
        if (t.equals("addr")) r.put("msg_id", id(u));
        if (hide && !t.equals("addr") && !t.equals("part")) r.put("hidden", "1");
        next++;
        table(t).put(next, r);
        return Uri.parse((t.equals("addr") || t.equals("part") ? "content://mms/" + t : u.toString()) + "/" + next);
    }

    public int update(Uri u, ContentValues v, String sel, String[] args) {
        if (refused(u, "write")) return 0;
        int n = 0;
        for (Map.Entry<Long, Map<String, String>> e : table(name(u)).entrySet()) {
            if (!match(u, e.getKey(), e.getValue(), sel, args)) continue;
            for (Map.Entry<String, Object> x : v.m.entrySet())
                e.getValue().put(x.getKey(), x.getValue() == null ? null : x.getValue().toString());
            n++;
        }
        return n;
    }

    public int delete(Uri u, String sel, String[] args) {
        if (refused(u, "write") || stuck) return 0;
        int n = 0;
        for (Iterator<Map.Entry<Long, Map<String, String>>> it = table(name(u)).entrySet().iterator(); it.hasNext(); ) {
            Map.Entry<Long, Map<String, String>> e = it.next();
            if (!match(u, e.getKey(), e.getValue(), sel, args)) continue;
            it.remove();
            n++;
            if (!name(u).equals("pdu")) continue;
            String id = Long.toString(e.getKey());
            table("addr").values().removeIf(r -> id.equals(r.get("msg_id")));
            table("part").values().removeIf(r -> id.equals(r.get("mid")));
        }
        return n;
    }

    public java.io.OutputStream openOutputStream(Uri u) throws java.io.FileNotFoundException {
        throw new java.io.FileNotFoundException("text parts only");
    }
}
EOF
cat > "$J/src/android/content/Context.java" <<'EOF'
package android.content;
public class Context {
    public final ContentResolver cr = new ContentResolver();
    public ContentResolver getContentResolver() { return cr; }
    @SuppressWarnings("unchecked")
    public <T> T getSystemService(Class<T> k) { return (T) new android.app.AppOpsManager(); }
    public String getPackageName() { return "com.nowhere.chooser"; }
}
EOF
cat > "$J/src/com/nowhere/chooser/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
import java.util.ArrayList;
import java.util.List;
final class DaemonSocket {
    static List<String> reply;
    static final List<String> sent = new ArrayList<>();
    static List<String> roundTripLinesOrNull(String msg, int cap) { return reply; }
    static String roundTrip(String msg, int cap) { sent.add(msg); return "OK\n"; }
}
EOF
cat > "$J/src/com/nowhere/chooser/RefuseCases.java" <<'EOF'
package com.nowhere.chooser;

import android.app.AppOpsManager;
import android.content.Context;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;

public class RefuseCases {
    static int fails = 0;

    static void check(String label, boolean cond, String got) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label + " -- got " + got); fails++; }
    }

    /** The kind: the log line's word, the provider's table, the DONE line's start and the two ops. */
    enum K {
        MMS("mms", "pdu", "REC-TEXT-PLAN-DONE\nmms\t", AppOpsManager.OPSTR_READ_SMS, AppOpsManager.OPSTR_WRITE_SMS);

        final String word, table, done, read, write;

        K(String word, String table, String done, String read, String write) {
            this.word = word; this.table = table; this.done = done; this.read = read; this.write = write;
        }

        void run(Context c) { RecMmsApply.run(c); }

        /** One op line for record n; an f carries read and seen set. */
        String op(char k, int n) {
            String fl = k == 'f' ? "1" : "0";
            return k + "\t6d" + (30 + n) + "\t1\t" + (1000 + n) + "\t0\t" + fl + "\t" + fl + "\t0\t137:2b3135,151:x\t" + (n == 4 ? "686f,-" : "686f") + "\t0";
        }

        /** Record n as the provider stores it, unread. */
        Map<String, String> row(int n) {
            return cols("m_id", "m" + n, "msg_box", "1", "date", "" + (1000 + n), "date_sent", "0", "read", "0", "seen", "0", "locked", "0");
        }

        long holds(Context c, int n) {
            return c.cr.table(table).values().stream().filter(r -> ("" + (1000 + n)).equals(r.get("date"))).count();
        }
    }

    /** How many rows of table t belong to message 4, whose row id they hold in col. */
    static long children(Context c, String t, String col) {
        long n = 0;
        for (Map.Entry<Long, Map<String, String>> e : c.cr.table("pdu").entrySet())
            if ("1004".equals(e.getValue().get("date")))
                for (Map<String, String> r : c.cr.table(t).values()) if (e.getKey().toString().equals(r.get(col))) n++;
        return n;
    }

    static Map<String, String> cols(String... kv) {
        Map<String, String> m = new LinkedHashMap<>();
        for (int i = 0; i < kv.length; i += 2) m.put(kv[i], kv[i + 1]);
        return m;
    }

    /** A session whose provider holds records 1 and 2, with nothing refused. */
    static Context session(K k) {
        AppOpsManager.modes.clear();
        Context c = new Context();
        c.cr.table(k.table).put(1L, k.row(1));
        c.cr.table(k.table).put(2L, k.row(2));
        return c;
    }

    /** Apply a plan of these ops; the DONE line's counts {inserted, deleted, flagged, failed, seen}, seen -1 when the line
     *  has four. Null: not exactly one DONE line of this kind. */
    static int[] apply(K k, Context c, String... ops) {
        String[] r = new String[ops.length + 2];
        r[0] = "OK " + ops.length;
        System.arraycopy(ops, 0, r, 1, ops.length);
        r[r.length - 1] = "END";
        DaemonSocket.reply = Arrays.asList(r);
        DaemonSocket.sent.clear();
        k.run(c);
        if (DaemonSocket.sent.size() != 1 || !DaemonSocket.sent.get(0).startsWith(k.done)) return null;
        String[] f = DaemonSocket.sent.get(0).substring(k.done.length()).trim().split("\t");
        int[] n = {-1, -1, -1, -1, -1};
        for (int i = 0; i < f.length; i++) n[i] = Integer.parseInt(f[i]);
        return n;
    }

    static boolean is(int[] n, int ins, int del, int flg, int failed, int seen) {
        return Arrays.equals(n, new int[]{ins, del, flg, failed, seen});
    }

    static String say(int[] n) {
        return n == null ? "no DONE line" : "ins=" + n[0] + " del=" + n[1] + " flg=" + n[2] + " failed=" + n[3]
                + (n[4] < 0 ? "" : " seen=" + n[4]);
    }

    public static void main(String[] a) {
        for (K k : K.values()) {
            String w = " " + k.word + ": ";
            String[] plan = {k.op('d', 1), k.op('f', 2), k.op('i', 3), k.op('i', 4)};

            // RF1: both ops refused, as in a session whose profile owns no SIM of the phone.
            Context c = session(k);
            c.cr.refused.add(k.read);
            c.cr.refused.add(k.write);
            AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
            AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
            int[] n = apply(k, c, plan);
            check("RF1" + w + "a pass the phone refuses reports every op failed and nothing done", is(n, 0, 0, 0, 4, 0), say(n));
            c = session(k);
            c.cr.refused.add(k.write);
            AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
            n = apply(k, c, plan);
            check("RF1" + w + "a pass whose writes alone are refused reports every op failed", is(n, 0, 0, 0, 4, 0), say(n));

            // RF2: the same refusal, met only by the writes themselves (the op check does not see it).
            c = session(k);
            c.cr.refused.add(k.read);
            c.cr.refused.add(k.write);
            n = apply(k, c, plan);
            check("RF2" + w + "an insert whose answer ends in /0 is failed, not inserted",
                    n != null && n[0] == 0 && n[3] >= 2 && n[4] == 0, say(n));

            // RF3: only the look-up is refused. An empty answer is not "absent": a row already there must not double.
            c = session(k);
            c.cr.refused.add(k.read);
            AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
            n = apply(k, c, k.op('i', 1));
            check("RF3" + w + "a row already there is not inserted again when the look-up is refused",
                    k.holds(c, 1) == 1 && is(n, 0, 0, 0, 1, 0), say(n) + ", copies " + k.holds(c, 1));

            // RF4: the insert answers a row, and no look-up finds it afterwards.
            c = session(k);
            c.cr.hide = true;
            n = apply(k, c, k.op('i', 3));
            check("RF4" + w + "a row stored but not shown to this session is inserted, not failed and not seen", is(n, 1, 0, 0, 0, 0), say(n));
            // RF5: nothing refused. Everything is done and seen; the same inserts again double nothing and are seen again.
            c = session(k);
            n = apply(k, c, plan);
            Map<String, String> two = c.cr.table(k.table).get(2L);
            check("RF5" + w + "a pass that is allowed does every op and sees every insert", is(n, 2, 1, 1, 0, 2)
                    && k.holds(c, 1) == 0 && k.holds(c, 3) == 1 && k.holds(c, 4) == 1
                    && "1".equals(two.get("read")), say(n));
            n = apply(k, c, k.op('i', 3), k.op('i', 4));
            check("RF5" + w + "the same inserts again are found, not doubled, and seen", is(n, 0, 0, 0, 0, 2)
                    && k.holds(c, 3) == 1 && k.holds(c, 4) == 1, say(n));

            // RF6: a delete that moves nothing.
            c = session(k);
            c.cr.stuck = true;
            n = apply(k, c, k.op('d', 1));
            check("RF6" + w + "a delete that moves nothing while the row is still there is failed", is(n, 0, 0, 0, 1, 0), say(n));
            n = apply(k, c, k.op('d', 5));
            check("RF6" + w + "a delete of a row that is not there is no failure", is(n, 0, 0, 0, 0, 0), say(n));

            // RF9: the refusal begins in the middle of a pass, before each question to the provider in turn. A delete that did
            // not happen is failed: an empty answer to its look-up means "gone" only while the ops are still allowed.
            for (int at = 0; at < 4; at++) {
                Context b = session(k);
                b.cr.in = at;
                b.cr.then = () -> {
                    b.cr.refused.add(k.read);
                    b.cr.refused.add(k.write);
                    AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
                    AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
                };
                n = apply(k, b, k.op('d', 1), k.op('i', 3));
                boolean still = k.holds(b, 1) == 1, added = k.holds(b, 3) == 1;
                check("RF9" + w + "a delete that a refusal in the middle of the pass stopped is failed (question " + at + ")", n != null
                        && (n[1] == 1) == !still && n[3] == (still ? 1 : 0) + (added ? 0 : 1), say(n) + ", row 1 still there " + still);
                check("RF9" + w + "no insert is called seen that is not there (question " + at + ")", n != null
                        && (added || (n[0] == 0 && n[4] == 0)), say(n) + ", row 3 there " + added);
            }
            // RF9: the refusal ends in the middle: the pass was refused at its start, so nothing is written.
            Context e = session(k);
            e.cr.refused.add(k.read);
            e.cr.refused.add(k.write);
            AppOpsManager.modes.put(k.read, AppOpsManager.MODE_IGNORED);
            AppOpsManager.modes.put(k.write, AppOpsManager.MODE_IGNORED);
            e.cr.in = 0;
            e.cr.then = () -> { e.cr.refused.clear(); AppOpsManager.modes.clear(); };
            n = apply(k, e, k.op('d', 1), k.op('i', 3));
            check("RF9" + w + "a refusal that ends after the pass began: all failed, nothing written", is(n, 0, 0, 0, 2, 0)
                    && k.holds(e, 3) == 0, say(n));
        }

        // RF2 for a message with no address and no text: no child row is there to fail in its place.
        Context bare = session(K.MMS);
        bare.cr.refused.add(K.MMS.read);
        bare.cr.refused.add(K.MMS.write);
        int[] m = apply(K.MMS, bare, "i\t6d33\t1\t1003\t0\t0\t0\t0\t.\t.\t0");
        check("RF2 mms: a refused message with no address and no text is failed, not inserted", is(m, 0, 0, 0, 1, 0), say(m));

        // RF7: the pdu row lands and a child row does not.
        for (String t : new String[]{"addr", "part"}) {
            Context c = session(K.MMS);
            c.cr.refuseInto = t;
            int[] n = apply(K.MMS, c, K.MMS.op('i', 3));
            check("RF7 mms: a refused " + t + " insert fails the message, and no row of it stays", is(n, 0, 0, 0, 1, 0)
                    && K.MMS.holds(c, 3) == 0, say(n) + ", rows " + K.MMS.holds(c, 3));
        }

        // RF10: the app is stopped in the middle of a pass, at every question to the provider in turn. The message has two
        // addresses and two texts.
        for (int at = 0; at < 18; at++) {
            Context c = session(K.MMS);
            c.cr.in = at;
            c.cr.then = () -> c.cr.dead = true;
            apply(K.MMS, c, K.MMS.op('i', 4));
            c.cr.dead = false;
            c.cr.in = -1;
            long rows = K.MMS.holds(c, 4), parts = children(c, "part", "mid");
            check("RF10 mms: stopped at question " + at + ", the message is absent, without a part, or whole",
                    rows == 0 || (rows == 1 && (parts == 0 || parts == 2)), "rows " + rows + ", parts " + parts);
            int[] n = apply(K.MMS, c, K.MMS.op('i', 4));
            parts = children(c, "part", "mid");
            long addrs = children(c, "addr", "msg_id");
            check("RF10 mms: the pass after a stop at question " + at + " leaves it whole, once", K.MMS.holds(c, 4) == 1
                    && parts == 2 && addrs == 2 && c.cr.table("part").size() == 2 && n != null && n[3] == 0 && n[4] == 1,
                    say(n) + ", rows " + K.MMS.holds(c, 4) + ", parts " + parts + " of " + c.cr.table("part").size() + ", addresses " + addrs);
        }

        check("RF8 every log line holds five counts only", !android.util.Log.lines.isEmpty() && android.util.Log.lines.stream().allMatch(
                l -> l.equals("mms part") || l.matches("rec mms plan: inserted [0-9]+, deleted [0-9]+, flagged [0-9]+, failed [0-9]+, seen [0-9]+")),
                "a line of another form");
        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
mkdir -p "$J/out"
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$J/out" $(find "$J/src" -name '*.java') 2>"$J/javac.err"; then
  no "RF0 the applier and its model provider did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  EF=$FAIL
  OUT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.RefuseCases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "RF0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = "$EF" ]; then no "RF0 the case run exited $RC with no failed case"; fi
fi

# --- M11: CredentialService runs the MMS apply right after the SMS apply -----------------------------------------
echo "== M11 CredentialService.java wiring =="
m_mms=$(bline "$TEL" '                    if (!live) RecMmsApply.run(this); // NWP-20261229-07: then the merged MMS plan (text-only MMS in v1)')
m_between=$(printf '%s\n' "$TEL" | awk -v a="$s_sms" -v b="$m_mms" 'NR > a && NR < b && !/^ *\/\// { n++ } END { print n + 0 }')
if [ "$m_between" = 0 ]; then
  inorder "M11 CredentialService runs RecMmsApply.run only when not live, right after RecSmsApply.run, inside the try" \
          "$c_try" "$c_run" "$s_sms" "$m_mms" "$c_fin"
else no "M11 CredentialService runs $m_between statement line(s) between RecSmsApply.run and RecMmsApply.run"; fi
n_mmsrun=$(grep -c 'RecMmsApply\.run(' "$CRED")
if [ "$n_mmsrun" = 1 ]; then ok "M11 CredentialService calls RecMmsApply.run once"; else no "M11 CredentialService calls RecMmsApply.run on $n_mmsrun lines, not 1"; fi

# --- mutations ------------------------------------------------------------------------------------------
if [ "$MUTATE" = yes ]; then
  echo
  echo "== mutations (each MUST be convicted) =="
  M=$(mktemp -d -p "$W")
  # mutate <label> <file name in SRC> <perl program> <text of the FAIL line that must convict it>
  mutate(){
    local rc out f
    rm -rf "$M/src"; mkdir -p "$M/src"
    for f in RecCallPlan.java RecCallApply.java CredentialService.java RecSmsPlan.java RecSmsApply.java \
             RecContactPlan.java RecContactApply.java RecEventPlan.java RecEventApply.java RecMmsPlan.java \
             RecMmsApply.java TelIngest.java RecWrite.java; do
      cp "$SRC/$f" "$M/src/$f" || { no "MUTATION BROKEN (no $f to copy): $1"; return; }
    done
    if ! perl -0pe "$3" "$SRC/$2" > "$M/src/$2" 2>"$M/err"; then no "MUTATION BROKEN (perl): $1"; return; fi
    if cmp -s "$SRC/$2" "$M/src/$2"; then no "MUTATION INERT: $1"; return; fi
    out=$(bash "$0" "$M/src" 2>&1); rc=$?
    case "$rc" in
      0) no "NOT CONVICTED: $1 -- suite passes on broken code" ;;
      1)
        if printf '%s\n' "$out" | grep -F -- '  FAIL  ' | grep -qF -- "$4"; then ok "convicted: $1"
        else no "WRONG CHECK: $1 -- failed, but not on: $4"; fi ;;
      *) no "MUTATION BROKEN (suite exited $rc, not a failed check): $1" ;;
    esac
  }
  mutate "M1 the op count not checked" RecCallPlan.java \
         's/\n        if \(reply\.size\(\) != n \+ 2\) return null;//' 'J2 a count one too high'
  mutate "M2 the op order not enforced" RecCallPlan.java \
         's/\n            if \(r < rank\) return null;//' 'J2 an f before a d'
  mutate "M3 x read as NULL" RecCallPlan.java \
         's/if \("x"\.equals\(f\)\) return "";/if ("x".equals(f)) return null;/' 'J3 x is the empty number'
  mutate "M4 IS NULL replaced by =?" RecCallPlan.java \
         's/v\[k\] == null \? " IS NULL" : "=\?"/"=?"/' 'J4 a NULL number is number IS NULL'
  mutate "M5 the plan applied in the live branch" CredentialService.java \
         's/if \(!live\) RecCallApply\.run\(this\);/if (live) RecCallApply.run(this);/' 'J5 CredentialService runs RecCallApply.run only when not live'
  mutate "M6 inserts done before deletes" RecCallApply.java \
         's/plan\.deletes\) \{/plan.SWAP) {/; s/plan\.inserts\) \{/plan.deletes) {/; s/plan\.SWAP\) \{/plan.inserts) {/' \
         'J5 RecCallApply.run reads the plan'

  mutate "SM1 the SMS op order not enforced" RecSmsPlan.java \
         's/\n            if \(r < rank\) return null;//' 'S2 an f before a d'
  mutate "SM2 a ? accepted in an SMS integer field" RecSmsPlan.java \
         's/return "-"\.equals\(s\) \|\| INT/return "-".equals(s) || "?".equals(s) || INT/' 'S2 a ? in field 1 is null'
  mutate "SM3 a NULL SMS field as =?" RecSmsPlan.java \
         's/v\[k\] == null \? " IS NULL" : "=\?"/"=?"/' 'S4 a NULL type is type IS NULL'
  mutate "SM4 the SMS insert without its look-up" RecSmsApply.java \
         's/\n                Boolean present = present\(cr, uri, o\);\n                if \(present == null\) \{ failed\+\+; continue; \}\n                if \(present\) continue;//' \
         'S5 the insert loop looks up before it inserts'
  mutate "SM5 REC-TEXT-PLAN-DONE sent inside the insert loop" RecSmsApply.java \
         's/(\n                if \(RecWrite\.row\(cr\.insert\(uri, v\)\)\) ins\+\+; else failed\+\+;)(.*?)\n        (DaemonSocket\.roundTrip\("REC-TEXT-PLAN-DONE[^\n]*)/$1\n                $3$2/s' \
         'S5 RecSmsApply.run reads the sms plan'
  mutate "SM6 the SMS plan applied in the live branch" CredentialService.java \
         's/if \(!live\) RecSmsApply\.run\(this\);/if (live) RecSmsApply.run(this);/' 'S5 CredentialService runs RecSmsApply.run only when not live'

  # The answers of a phone that refuses. One planted fault a guard; each applier holds its own guards.
  mutate "RW1 a refused op read as allowed" RecWrite.java \
         's/\n +if \(m == AppOpsManager\.MODE_IGNORED \|\| m == AppOpsManager\.MODE_ERRORED\) return false;//' \
         'RF3 call: a row already there is not inserted again'
  mutate "RW2 an answer that ends in /0 taken for a row" RecWrite.java \
         's/parseId\(u\) > 0/parseId(u) >= 0/' 'RF2 call: an insert whose answer ends in /0'
  mutate "RW3 the call pass does not ask about its read op" RecCallApply.java \
         's/AppOpsManager\.OPSTR_READ_CALL_LOG, //' \
         'RF3 call: a row already there is not inserted again'
  mutate "RW4 the sms pass does not ask about its read op" RecSmsApply.java \
         's/AppOpsManager\.OPSTR_READ_SMS, //' \
         'RF3 sms: a row already there is not inserted again'
  mutate "RW6 the call pass does not ask about its write op" RecCallApply.java \
         's/, AppOpsManager\.OPSTR_WRITE_CALL_LOG\)/)/' \
         'RF1 call: a pass whose writes alone are refused'
  mutate "RW7 the sms pass does not ask about its write op" RecSmsApply.java \
         's/, AppOpsManager\.OPSTR_WRITE_SMS\)/)/' \
         'RF1 sms: a pass whose writes alone are refused'
  mutate "RW9 any answer to a call insert taken for a row" RecCallApply.java \
         's/RecWrite\.row\(cr\.insert\(uri, v\)\)/cr.insert(uri, v) != null/' \
         'RF2 call: an insert whose answer ends in /0'
  mutate "RW10 any answer to an SMS insert taken for a row" RecSmsApply.java \
         's/RecWrite\.row\(cr\.insert\(uri, v\)\)/cr.insert(uri, v) != null/' \
         'RF2 sms: an insert whose answer ends in /0'
  mutate "RW14 the call DONE line says seen without a look-up" RecCallApply.java \
         's/"\\t" \+ seen \+ "\\n"/"\\t" + ins + "\\n"/' \
         'RF4 call: a row stored but not shown'
  mutate "RW15 the sms DONE line says seen without a look-up" RecSmsApply.java \
         's/"\\t" \+ seen \+ "\\n"/"\\t" + ins + "\\n"/' \
         'RF4 sms: a row stored but not shown'
  mutate "RW17 a call delete that moved nothing not looked up" RecCallApply.java \
         's/!Boolean\.FALSE\.equals\(present\(cr, uri, o\)\)\n +\|\| //' \
         'RF6 call: a delete that moves nothing'
  mutate "RW18 a sms delete that moved nothing not looked up" RecSmsApply.java \
         's/!Boolean\.FALSE\.equals\(present\(cr, uri, o\)\)\n +\|\| //' \
         'RF6 sms: a delete that moves nothing'
  mutate "RW20 a call delete does not ask again whether the phone still answers" RecCallApply.java \
         's/\n +\|\| !(RecWrite\.)?allowed\(ctx[^\n]*\)\) failed\+\+;/) failed++;/' \
         'RF9 call: a delete that a refusal in the middle'
  mutate "RW21 a sms delete does not ask again whether the phone still answers" RecSmsApply.java \
         's/\n +\|\| !(RecWrite\.)?allowed\(ctx[^\n]*\)\) failed\+\+;/) failed++;/' \
         'RF9 sms: a delete that a refusal in the middle'

  mutate "C6 the contact op's k not checked" RecContactPlan.java \
         's/\n            if \(rows\.size\(\) != k\) return null;//' 'C2 an r with an extra + line is null'
  mutate "C7 a 16-field + line accepted" RecContactPlan.java \
         's/if \(f\.length != 17 \|\|/if (f.length < 16 ||/' 'C2 a 16-field + line is null'
  mutate "C8 the replace reads, so deletes, the id row" RecContactApply.java \
         's/\n                if \(RecContactPlan\.isPrivate\(r\[0\]\)\) continue;//' 'C4 the replace read skips the id and group-membership rows'
  mutate "C9 the contact insert without its held-nid check" RecContactApply.java \
         's/\n                if \(held == null\) \{ failed\+\+; continue; \}\n                if \(held >= 0\) continue;//' \
         'C4 the insert loop looks up the nid before it inserts'
  mutate "C10 REC-RECORD-PLAN-DONE sent inside the insert loop" RecContactApply.java \
         's/(\n                ins\+\+;)(.*?)\n        (DaemonSocket\.roundTrip\("REC-RECORD-PLAN-DONE[^\n]*)/$1\n                $3$2/s' \
         'C4 RecContactApply.run asks the contact plan'
  mutate "C11 the contact plan applied in the live branch" CredentialService.java \
         's/if \(!live\) RecContactApply\.run\(this\);/if (live) RecContactApply.run(this);/' 'C5 CredentialService runs RecContactApply.run only when not live'
  mutate "C12 diff matches nothing, so a replace rewrites every row" RecContactPlan.java \
         's/!used\[b\] && Arrays\.deepEquals\(l\.get\(a\), r\.get\(b\)\)/!used[b] \&\& false/' 'C3 equal rows are kept'

  mutate "E6 an unsorted reminders list accepted" RecEventPlan.java \
         's/\n            if \(t > 0 && toks\[t - 1\]\.compareTo\(toks\[t\]\) > 0\) return false;//' 'E2 unsorted reminders are null'
  mutate "E7 deleted 1 accepted" RecEventPlan.java \
         's/case .z.: return "0"\.equals\(s\);/case '"'"'z'"'"': return intField(s);/' 'E2 deleted 1 is null'
  mutate "E8 the LOCAL filter removed from the look-up" RecEventApply.java \
         's/ AND "\n\s+\+ CalendarContract\.Events\.ACCOUNT_TYPE \+ "=\?",\n(\s+)new String\[\]\{RecEventPlan\.text\(uid\), CalendarContract\.ACCOUNT_TYPE_LOCAL\}/",\n$1new String[]{RecEventPlan.text(uid)}/; s/\n {16}if \(CalendarContract\.ACCOUNT_TYPE_LOCAL\.equals\(c\.getString\(1\)\)\) return c\.getLong\(0\);\n(\s+\}\n\s+return -1L;)/\n                return c.getLong(0);\n$1/' \
         'E4 find() is not the pinned LOCAL-only'
  mutate "E9 the event insert without its look-up" RecEventApply.java \
         's/\n {16}Long id = find\(cr, o\.uid\);\n {16}if \(id == null\) \{ failed\+\+; continue; \}\n {16}if \(id >= 0\) continue;//' \
         'E4 the insert loop looks up before it inserts'
  mutate "E10 REC-RECORD-PLAN-DONE sent inside the insert loop" RecEventApply.java \
         's/(\n                ins\+\+;)(.*?)\n        (DaemonSocket\.roundTrip\("REC-RECORD-PLAN-DONE[^\n]*)/$1\n                $3$2/s' \
         'E4 RecEventApply.run reads the event plan'
  mutate "E11 the event plan applied in the live branch" CredentialService.java \
         's/if \(!live\) RecEventApply\.run\(this\);/if (live) RecEventApply.run(this);/' 'E5 CredentialService runs RecEventApply.run only when not live'
  mutate "E12 the event insert committed before its children (RF-001)" RecEventApply.java \
         's/\n {16}b\.add\(ContentProviderOperation\.newInsert\(CalendarContract\.Events\.CONTENT_URI\)\.withValues\(v\)\.build\(\)\);\n {16}children\(b, -1, o\);/\n                children(b, ContentUris.parseId(cr.insert(CalendarContract.Events.CONTENT_URI, v)), o);/' \
         'EA1 an i whose reminder insert fails leaves no event'
  mutate "E13 the event update committed before its children are replaced (RF-001)" RecEventApply.java \
         's/\n {16}b\.add\(ContentProviderOperation\.newUpdate\(eventUri\(id\)\)\.withValues\(content\(o\)\)\.withExpectedCount\(1\)\.build\(\)\);/\n                cr.update(eventUri(id), content(o), null, null);/' \
         'EA4 an r whose attendee insert fails keeps the old content'

  mutate "M12 the MMS op order not enforced" RecMmsPlan.java \
         's/\n            if \(r < rank\) return null;//' 'M8 an f before a d'
  mutate "M13 a ? accepted in an MMS integer field" RecMmsPlan.java \
         's/return "-"\.equals\(s\) \|\| INT/return "-".equals(s) || "?".equals(s) || INT/' 'M8 a ? in field 2 is null'
  mutate "M14 a NULL m_id as =?" RecMmsPlan.java \
         's/v\[k\] == null \? " IS NULL" : "=\?"/"=?"/' 'M9 a NULL m_id is m_id IS NULL'
  # A message that is not written, or not whole. One planted fault a guard.
  mutate "RW5 the mms pass does not ask about its read op" RecMmsApply.java \
         's/AppOpsManager\.OPSTR_READ_SMS, //' \
         'RF3 mms: a row already there is not inserted again'
  mutate "RW8 the mms pass does not ask about its write op" RecMmsApply.java \
         's/, AppOpsManager\.OPSTR_WRITE_SMS \}/ }/' \
         'RF1 mms: a pass whose writes alone are refused'
  mutate "RW11 any answer to a pdu insert taken for a row" RecMmsApply.java \
         's/if \(!TelIngest\.stored\(made\)\)/if (made == null)/' \
         'RF2 mms: a refused message with no address and no text'
  mutate "RW12 any answer to an addr insert taken for a row" RecMmsApply.java \
         's/!TelIngest\.stored\(cr\.insert\(addrUri, v\)\)/cr.insert(addrUri, v) == null/' \
         'RF7 mms: a refused addr insert'
  mutate "RW16 the mms DONE line says seen without a look-up" RecMmsApply.java \
         's/"\\t" \+ seen \+ "\\n"/"\\t" + ins + "\\n"/' \
         'RF4 mms: a row stored but not shown'
  mutate "RW19 a mms delete that moved nothing not looked up" RecMmsApply.java \
         's/!Boolean\.FALSE\.equals\(present\(cr, uri, o\)\) \|\| //' \
         'RF6 mms: a delete that moves nothing'
  mutate "RW22 a mms delete does not ask again whether the phone still answers" RecMmsApply.java \
         's/ \|\| !allowed\(ctx\)\) failed\+\+;/) failed++;/' \
         'RF9 mms: a delete that a refusal in the middle'
  mutate "RW23 a message row without its text taken for the message" RecMmsApply.java \
         's/long id = present \? unfinished\(cr, uri, o\) : -1;/long id = -1;/' \
         'RF10 mms: the pass after a stop'
  mutate "RW24 the parts moved before the addresses are written" RecMmsApply.java \
         's/(        for \(RecMmsPlan\.Addr a : RecMmsPlan\.addrs\(o\.addrs\)\) \{\n            ContentValues v = new ContentValues\(\);\n            v\.put\("address")/        ContentValues mv = new ContentValues(); mv.put("mid", id); cr.update(WAITING_PARTS, mv, null, null);\n$1/; s/return cr\.update\(WAITING_PARTS, v, null, null\) == want;/return true;/' \
         'RF10 mms: the pass after a stop'
  mutate "RW25 the parts of a stopped pass left waiting" RecMmsApply.java \
         's/\n        cr\.delete\(WAITING_PARTS, null, null\);[^\n]*//' \
         'RF10 mms: the pass after a stop'
  mutate "RW26 the addresses of a stopped pass left on the row" RecMmsApply.java \
         's/\n        cr\.delete\(addrUri, null, null\);[^\n]*//' \
         'RF10 mms: the pass after a stop'
  mutate "M15 the MMS insert without its look-up" RecMmsApply.java \
         's/\n                Boolean present = present\(cr, uri, o\);\n                if \(present == null\) \{ failed\+\+; continue; \}\n                long id = [^\n]*\n                if \(present && id < 0\) continue;/\n                long id = -1;/' \
         'M10 the insert loop skips a media MMS, looks up before it inserts'
  mutate "M16 a failed part write goes unnoticed" RecMmsApply.java \
         's/if \(!TelIngest\.insertMmsPart\(ctx, WAITING, k, "text\/plain", "", bytes, TelSub\.NO_SUB\)\) return false;/TelIngest.insertMmsPart(ctx, WAITING, k, "text\/plain", "", bytes, TelSub.NO_SUB);/' \
         'M10 a failed part write answers false'
  mutate "M17 the MMS plan applied in the live branch" CredentialService.java \
         's/if \(!live\) RecMmsApply\.run\(this\);/if (live) RecMmsApply.run(this);/' 'M11 CredentialService runs RecMmsApply.run only when not live'
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
