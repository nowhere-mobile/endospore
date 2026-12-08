#!/usr/bin/env bash
# test-rec-call-plan-java.sh [<chooser src dir>] [--mutate] -- the session applies the agent's merged call plan
# (NWP-20261225-05; convergence slice 3, chooser half; docs/multi-device-convergence.md 6.3, 10 row 3).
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
#   bash test-rec-call-plan-java.sh            # the cases
#   bash test-rec-call-plan-java.sh --mutate   # ... plus six mutants that must each be CONVICTED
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
for f in "$PLAN" "$APPLY" "$CRED"; do [ -f "$f" ] || { echo "no such file: $f" >&2; exit 2; }; done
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
r_done=$(bline "$RUN" '        DaemonSocket.roundTrip("REC-PLAN-DONE\n" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\n", 10_000);')
# the last line that closes a loop at the method's own indent, before the done line
r_close=$(printf '%s\n' "$RUN" | awk -v d="$r_done" 'NR < d && /^        }$/ { n = NR } END { print n + 0 }')
inorder "J5 RecCallApply.run reads the plan, returns on null, grants, then deletes, flags, inserts, then REC-PLAN-DONE" \
        "$r_get" "$r_null" "$r_grant" "$r_del" "$r_flg" "$r_ins" "$r_close" "$r_done"
n_done=$(grep -c 'roundTrip("REC-PLAN-DONE' "$APPLY")
if [ "$n_done" = 1 ]; then ok "J5 REC-PLAN-DONE is sent from exactly one line"; else no "J5 REC-PLAN-DONE is sent from $n_done lines, not 1"; fi
LOGS=$(grep -F 'android.util.Log' "$APPLY")
if [ "$LOGS" = '        android.util.Log.i("NowhereChooser", "rec call plan: inserted " + ins + ", deleted " + del + ", flagged " + flg' ]; then
  ok "J5 RecCallApply logs one line, its four counts only"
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

# --- mutations ------------------------------------------------------------------------------------------
if [ "$MUTATE" = yes ]; then
  echo
  echo "== mutations (each MUST be convicted) =="
  M=$(mktemp -d -p "$W")
  # mutate <label> <file name in SRC> <perl program> <text of the FAIL line that must convict it>
  mutate(){
    local rc out f
    rm -rf "$M/src"; mkdir -p "$M/src"
    for f in RecCallPlan.java RecCallApply.java CredentialService.java; do cp "$SRC/$f" "$M/src/$f"; done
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
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
