package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.regex.Pattern;

/** NWP-20261225-05 (convergence slice 3, chooser half; docs/multi-device-convergence.md 6.3, 10 row 3): the call plan
 *  the login daemon serves at GET-REC-PLAN, parsed. The agent owns the merge (which calls exist, which were deleted,
 *  which are read); the chooser only applies its answer through the call-log provider (RecCallApply). PURE: java.*
 *  only, so test-rec-call-plan-java.sh compiles and runs it under javac.
 *
 *  The wire (pinned, the same as the agent's): `NONE`, or `OK <n>`, n op lines and `END`. An op line is TAB-separated
 *  in `nowhere_db_fix calllog-rows` encoding (number: lower-case hex of the stored bytes, `x` empty, `-` NULL; an
 *  integer decimal, `-` NULL):
 *    d <number> <date> <duration> <type>                 delete every row with these four identity fields
 *    f <number> <date> <duration> <type> <new> <is_read> set NEW and IS_READ on every such row
 *    i <number> <date> <duration> <type> <new> <is_read> insert this call
 *  Ops come in the order d, f, i. Anything else -- a wrong count, a missing END, an op out of order, a field the
 *  grammar does not allow (the agent's `?` included) -- is not a plan: parse answers null and nothing is applied. */
final class RecCallPlan {
    private RecCallPlan() {}

    /** One op. Every field is the wire text as validated; `-` is NULL. */
    static final class Op {
        final char kind;
        final String number, date, duration, type, isNew, isRead;

        Op(char kind, String number, String date, String duration, String type, String isNew, String isRead) {
            this.kind = kind; this.number = number; this.date = date; this.duration = duration; this.type = type;
            this.isNew = isNew; this.isRead = isRead;
        }
    }

    /** A parsed plan: the ops of each kind, in wire order. */
    static final class Plan {
        final List<Op> deletes, flags, inserts;

        Plan(List<Op> deletes, List<Op> flags, List<Op> inserts) {
            this.deletes = Collections.unmodifiableList(deletes);
            this.flags = Collections.unmodifiableList(flags);
            this.inserts = Collections.unmodifiableList(inserts);
        }
    }

    private static final Pattern HEADER = Pattern.compile("OK (0|[1-9][0-9]{0,8})");
    private static final Pattern HEX = Pattern.compile("([0-9a-f]{2})+");
    private static final Pattern INT = Pattern.compile("-?[0-9]{1,19}");

    /** The plan in `reply` (the daemon's lines, as DaemonSocket.roundTripLinesOrNull reads them), or null: no reply,
     *  `NONE`, or anything the wire does not allow. Null means apply nothing. */
    static Plan parse(List<String> reply) {
        if (reply == null || reply.isEmpty()) return null;
        String head = reply.get(0);
        if (head == null || !HEADER.matcher(head).matches()) return null;
        int n = Integer.parseInt(head.substring(3));
        if (reply.size() != n + 2) return null;
        if (!"END".equals(reply.get(n + 1))) return null;
        List<Op> deletes = new ArrayList<>(), flags = new ArrayList<>(), inserts = new ArrayList<>();
        int rank = 0;
        for (int k = 1; k <= n; k++) {
            Op o = op(reply.get(k));
            if (o == null) return null;
            int r = o.kind == 'd' ? 0 : o.kind == 'f' ? 1 : 2;
            if (r < rank) return null;
            rank = r;
            (r == 0 ? deletes : r == 1 ? flags : inserts).add(o);
        }
        return new Plan(deletes, flags, inserts);
    }

    /** One op line, or null when it is not one of the three shapes. */
    private static Op op(String line) {
        if (line == null) return null;
        String[] f = line.split("\t", -1);
        if (f.length == 0 || f[0].length() != 1) return null;
        char kind = f[0].charAt(0);
        int want = kind == 'd' ? 5 : (kind == 'f' || kind == 'i') ? 7 : -1;
        if (f.length != want) return null;
        if (!numberField(f[1])) return null;
        for (int k = 2; k < f.length; k++) if (!intField(f[k])) return null;
        return kind == 'd' ? new Op(kind, f[1], f[2], f[3], f[4], null, null)
                           : new Op(kind, f[1], f[2], f[3], f[4], f[5], f[6]);
    }

    private static boolean numberField(String s) {
        return "x".equals(s) || "-".equals(s) || HEX.matcher(s).matches();
    }

    private static boolean intField(String s) {
        return "-".equals(s) || INT.matcher(s).matches();
    }

    /** A validated number field as the provider stores it: hex -> its UTF-8 text, `x` -> "", `-` -> null. */
    static String number(String f) {
        if ("-".equals(f)) return null;
        if ("x".equals(f)) return "";
        byte[] b = new byte[f.length() / 2];
        for (int k = 0; k < b.length; k++) b[k] = (byte) Integer.parseInt(f.substring(2 * k, 2 * k + 2), 16);
        return new String(b, StandardCharsets.UTF_8);
    }

    /** The provider selection for an op's identity: NUMBER, DATE, DURATION, TYPE, each `<col>=?` or `<col> IS NULL`. */
    static String where(Op o) {
        String[] v = identity(o);
        StringBuilder sb = new StringBuilder();
        for (int k = 0; k < COLS.length; k++) {
            if (k > 0) sb.append(" AND ");
            sb.append(COLS[k]).append(v[k] == null ? " IS NULL" : "=?");
        }
        return sb.toString();
    }

    /** The selection arguments for where(o): the non-NULL identity values, in the same order. */
    static String[] args(Op o) {
        List<String> a = new ArrayList<>();
        for (String s : identity(o)) if (s != null) a.add(s);
        return a.toArray(new String[0]);
    }

    /** CallLog.Calls.NUMBER, DATE, DURATION, TYPE (the column names, so this class stays java.* only). */
    static final String[] COLS = { "number", "date", "duration", "type" };

    /** The four identity values as provider text: the number decoded, an integer as its decimal, NULL as null. */
    private static String[] identity(Op o) {
        return new String[]{ number(o.number), nul(o.date), nul(o.duration), nul(o.type) };
    }

    /** An integer field's value: `-` -> null, else the decimal text. */
    static String nul(String f) {
        return "-".equals(f) ? null : f;
    }
}
