package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.regex.Pattern;

/** NWP-20261229-06 (convergence slice 5, the chooser's event half; docs/multi-device-convergence.md 8, 10 row 5): the
 *  event plan the login daemon serves at GET-REC-RECORD-PLAN for the kind event, parsed. RecSmsPlan's twin: the agent
 *  owns the merge (which events exist, which were deleted, which changed); the chooser only applies its answer through
 *  the calendar provider, on LOCAL calendars only (RecEventApply). PURE: java.* only, so test-rec-call-plan-java.sh
 *  compiles and runs it under javac.
 *
 *  The wire (pinned, the same as the agent's): `NONE`, `ERR`, or `OK <n>`, n op lines and `END`. An op line is the op
 *  letter, then TAB-separated fields exactly as `nowhere_db_fix calendar-rows` prints them after its `e`:
 *    d <uid2445>                                   delete the local event holding this UID
 *    r <uid2445> <deleted> <title> .. <accessLevel> <reminders> <attendees>   replace that event's content
 *    i <uid2445> <deleted> <title> .. <accessLevel> <reminders> <attendees>   insert this event
 *  Text fields (uid2445, title, eventLocation, description, duration, eventTimezone, eventEndTimezone, rrule, rdate,
 *  exrule, exdate) are lower-case hex of the stored bytes, `x` empty, `-` NULL; the uid is hex only (an event with no
 *  UID is never a record). The integers (dtstart, dtend, allDay, availability, accessLevel) are decimal, `-` NULL;
 *  deleted is exactly `0`. reminders is `.` or `<minutes>:<method>` tokens (integers), attendees `.` or
 *  `<email>:<name>:<relationship>:<type>:<status>` tokens (two text, three integers), each list sorted by bytes and
 *  joined by `,` (core/agent/rec_event.go's rules). Ops come in the order d, r, i. Anything else -- a wrong count, a
 *  missing END, an op out of order, a field the grammar does not allow (the agent's `?` included) -- is not a plan:
 *  parse answers null and nothing is applied. */
final class RecEventPlan {
    private RecEventPlan() {}

    /** The fifteen content columns, fields[2..16] of an r or i op, by their CalendarContract.Events names (so this
     *  class stays java.* only). */
    static final String[] COLS = { "title", "eventLocation", "description", "dtstart", "dtend", "duration",
            "eventTimezone", "eventEndTimezone", "allDay", "rrule", "rdate", "exrule", "exdate", "availability",
            "accessLevel" };

    /** Whether COLS[k] is an integer column (else a text column). */
    static boolean intCol(int k) {
        return KINDS.charAt(k + 3) == 'i';
    }

    /** Each op-line field's rule, by index: o the op letter, u the uid (hex only), z deleted (exactly 0), h the text
     *  rule, i the integer rule, r the reminders list, a the attendees list. */
    private static final String KINDS = "ouzhhhiihhhihhhhiira";

    /** Index of the reminders and the attendees field in fields. */
    static final int REMINDERS = 17, ATTENDEES = 18;

    /** One op. uid is the wire text; fields is null for a d, else the nineteen wire fields uid2445 .. attendees. */
    static final class Op {
        final char kind;
        final String uid;
        final String[] fields;

        Op(char kind, String uid, String[] fields) {
            this.kind = kind; this.uid = uid; this.fields = fields;
        }

        /** The wire text of content column COLS[k]. */
        String col(int k) {
            return fields[k + 2];
        }
    }

    /** A parsed plan: the ops of each kind, in wire order. */
    static final class Plan {
        final List<Op> deletes, replaces, inserts;

        Plan(List<Op> deletes, List<Op> replaces, List<Op> inserts) {
            this.deletes = Collections.unmodifiableList(deletes);
            this.replaces = Collections.unmodifiableList(replaces);
            this.inserts = Collections.unmodifiableList(inserts);
        }
    }

    private static final Pattern HEADER = Pattern.compile("OK (0|[1-9][0-9]{0,8})");
    private static final Pattern HEX = Pattern.compile("([0-9a-f]{2})+");
    private static final Pattern INT = Pattern.compile("-?[0-9]{1,19}");

    /** The plan in `reply` (the daemon's lines, as DaemonSocket.roundTripLinesOrNull reads them), or null: no reply,
     *  `NONE`, `ERR`, or anything the wire does not allow. Null means apply nothing. */
    static Plan parse(List<String> reply) {
        if (reply == null || reply.isEmpty()) return null;
        String head = reply.get(0);
        if (head == null || !HEADER.matcher(head).matches()) return null;
        int n = Integer.parseInt(head.substring(3));
        if (reply.size() != n + 2) return null;
        if (!"END".equals(reply.get(n + 1))) return null;
        List<Op> deletes = new ArrayList<>(), replaces = new ArrayList<>(), inserts = new ArrayList<>();
        int rank = 0;
        for (int k = 1; k <= n; k++) {
            Op o = op(reply.get(k));
            if (o == null) return null;
            int r = o.kind == 'd' ? 0 : o.kind == 'r' ? 1 : 2;
            if (r < rank) return null;
            rank = r;
            (r == 0 ? deletes : r == 1 ? replaces : inserts).add(o);
        }
        return new Plan(deletes, replaces, inserts);
    }

    /** One op line, or null when it is not one of the three shapes. */
    private static Op op(String line) {
        if (line == null) return null;
        String[] f = line.split("\t", -1);
        if (f[0].length() != 1) return null;
        char kind = f[0].charAt(0);
        if (kind == 'd') {
            if (f.length != 2 || !HEX.matcher(f[1]).matches()) return null;
            return new Op(kind, f[1], null);
        }
        if ((kind != 'r' && kind != 'i') || f.length != KINDS.length()) return null;
        for (int k = 1; k < f.length; k++) {
            if (!field(KINDS.charAt(k), f[k])) return null;
        }
        String[] fields = new String[f.length - 1];
        System.arraycopy(f, 1, fields, 0, fields.length);
        return new Op(kind, f[1], fields);
    }

    private static boolean field(char rule, String s) {
        switch (rule) {
            case 'u': return HEX.matcher(s).matches();
            case 'z': return "0".equals(s);
            case 'h': return textField(s);
            case 'i': return intField(s);
            case 'r': return list(s, "ii");
            case 'a': return list(s, "hhiii");
            default: return false;
        }
    }

    /** A reminders or attendees field: `.`, or tokens of rules.length() `:`-separated parts (h the text rule, i the
     *  integer rule) joined by `,`, sorted by bytes (equal neighbours kept). */
    private static boolean list(String s, String rules) {
        if (".".equals(s)) return true;
        String[] toks = s.split(",", -1);
        for (int t = 0; t < toks.length; t++) {
            if (t > 0 && toks[t - 1].compareTo(toks[t]) > 0) return false;
            String[] p = toks[t].split(":", -1);
            if (p.length != rules.length()) return false;
            for (int j = 0; j < p.length; j++) {
                if (!(rules.charAt(j) == 'h' ? textField(p[j]) : intField(p[j]))) return false;
            }
        }
        return true;
    }

    private static boolean textField(String s) {
        return "x".equals(s) || "-".equals(s) || HEX.matcher(s).matches();
    }

    private static boolean intField(String s) {
        return "-".equals(s) || INT.matcher(s).matches();
    }

    /** A validated text field as the provider stores it: hex -> its UTF-8 text, `x` -> "", `-` -> null. */
    static String text(String f) {
        if ("-".equals(f)) return null;
        if ("x".equals(f)) return "";
        byte[] b = new byte[f.length() / 2];
        for (int k = 0; k < b.length; k++) b[k] = (byte) Integer.parseInt(f.substring(2 * k, 2 * k + 2), 16);
        return new String(b, StandardCharsets.UTF_8);
    }

    /** An integer field's value: `-` -> null, else the decimal text. */
    static String nul(String f) {
        return "-".equals(f) ? null : f;
    }

    /** A validated reminders field as its rows, in wire order: each {minutes, method}, an integer as its decimal text,
     *  NULL as null. `.` is no rows. */
    static List<String[]> reminders(String f) {
        List<String[]> rows = new ArrayList<>();
        if (".".equals(f)) return rows;
        for (String tok : f.split(",", -1)) {
            String[] p = tok.split(":", -1);
            rows.add(new String[]{ nul(p[0]), nul(p[1]) });
        }
        return rows;
    }

    /** A validated attendees field as its rows, in wire order: each {email, name, relationship, type, status}, email
     *  and name decoded as text(), the three integers as nul(). `.` is no rows. */
    static List<String[]> attendees(String f) {
        List<String[]> rows = new ArrayList<>();
        if (".".equals(f)) return rows;
        for (String tok : f.split(",", -1)) {
            String[] p = tok.split(":", -1);
            rows.add(new String[]{ text(p[0]), text(p[1]), nul(p[2]), nul(p[3]), nul(p[4]) });
        }
        return rows;
    }
}
