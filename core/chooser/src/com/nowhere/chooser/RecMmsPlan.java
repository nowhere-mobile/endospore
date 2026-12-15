package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.regex.Pattern;

/** NWP-20261229-07 (convergence slice 4, the chooser's MMS half; docs/multi-device-convergence.md 6.3, 10 row 4): the
 *  MMS plan the login daemon serves at GET-REC-TEXT-PLAN for the kind mms, parsed. RecSmsPlan's twin: the agent owns
 *  the merge; the chooser only applies its answer through the Telephony provider (RecMmsApply). PURE: java.* only, so
 *  test-rec-call-plan-java.sh compiles and runs it under javac.
 *
 *  The wire (pinned, the same as the agent's rec_text_wire.go): `NONE`, `ERR`, or `OK <n>`, n op lines and `END`. An
 *  op line is the op letter, then the `pdu` row's ten fields exactly as `nowhere_db_fix sms-rows` prints them,
 *  TAB-separated:
 *    d|f|i  m_id  msg_box  date  date_sent  read  seen  locked  addrs  texts  media
 *  m_id is lower-case hex of the stored bytes, `x` empty, `-` NULL; the six integers are decimal, `-` NULL. addrs is
 *  `.` (no addr row) or `<type>:<hex|x|->` tokens joined by `,`; texts is `.` (no text part) or the text parts, each
 *  hex, `x` or `-`, joined by `,` in part order; media is the count of the message's other parts (decimal, 1 to 9
 *  digits). d deletes every row with the identity, f sets read, seen and locked on it, i inserts the record. Ops come
 *  in the order d, f, i. Anything else -- a wrong count, a missing END, an op out of order, a field the grammar does
 *  not allow (the agent's `?` included), a malformed addrs or texts list -- is not a plan: parse answers null and
 *  nothing is applied. */
final class RecMmsPlan {
    private RecMmsPlan() {}

    /** One op. Every field is the wire text as validated; `-` is NULL. */
    static final class Op {
        final char kind;
        final String mId, msgBox, date, dateSent, read, seen, locked, addrs, texts, media;

        Op(char kind, String mId, String msgBox, String date, String dateSent, String read, String seen, String locked,
           String addrs, String texts, String media) {
            this.kind = kind; this.mId = mId; this.msgBox = msgBox; this.date = date; this.dateSent = dateSent;
            this.read = read; this.seen = seen; this.locked = locked; this.addrs = addrs; this.texts = texts;
            this.media = media;
        }
    }

    /** One addr row of an addrs field: its type (decimal text, or null) and its address (decoded, or null). */
    static final class Addr {
        final String type, address;

        Addr(String type, String address) {
            this.type = type; this.address = address;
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
    private static final Pattern MEDIA = Pattern.compile("[0-9]{1,9}");

    /** The plan in `reply` (the daemon's lines, as read by the chooser's line round trip), or null: no reply, `NONE`,
     *  `ERR`, or anything the wire does not allow. Null means apply nothing. */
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
        if (f.length != 11 || f[0].length() != 1) return null;
        char kind = f[0].charAt(0);
        if (kind != 'd' && kind != 'f' && kind != 'i') return null;
        if (!textField(f[1])) return null;
        for (int k = 2; k <= 7; k++) if (!intField(f[k])) return null;
        if (!addrsField(f[8]) || !textsField(f[9]) || !MEDIA.matcher(f[10]).matches()) return null;
        return new Op(kind, f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10]);
    }

    private static boolean textField(String s) {
        return "x".equals(s) || "-".equals(s) || HEX.matcher(s).matches();
    }

    private static boolean intField(String s) {
        return "-".equals(s) || INT.matcher(s).matches();
    }

    /** `.`, or `<type>:<text>` tokens joined by `,`: no empty token, one `:` a token, type an integer field. */
    private static boolean addrsField(String s) {
        if (".".equals(s)) return true;
        for (String tok : s.split(",", -1)) {
            int c = tok.indexOf(':');
            if (c < 0 || !intField(tok.substring(0, c)) || !textField(tok.substring(c + 1))) return false;
        }
        return true;
    }

    /** `.`, or text fields joined by `,`: no empty token. */
    private static boolean textsField(String s) {
        if (".".equals(s)) return true;
        for (String tok : s.split(",", -1)) if (!textField(tok)) return false;
        return true;
    }

    /** A validated text field as the provider stores it: hex -> its UTF-8 text, `x` -> "", `-` -> null. */
    static String text(String f) {
        if ("-".equals(f)) return null;
        if ("x".equals(f)) return "";
        byte[] b = new byte[f.length() / 2];
        for (int k = 0; k < b.length; k++) b[k] = (byte) Integer.parseInt(f.substring(2 * k, 2 * k + 2), 16);
        return new String(b, StandardCharsets.UTF_8);
    }

    /** A validated addrs field's addr rows, in wire order: `.` is none. */
    static List<Addr> addrs(String f) {
        List<Addr> out = new ArrayList<>();
        if (".".equals(f)) return out;
        for (String tok : f.split(",", -1)) {
            int c = tok.indexOf(':');
            out.add(new Addr(nul(tok.substring(0, c)), text(tok.substring(c + 1))));
        }
        return out;
    }

    /** A validated texts field's text parts, in part order, each decoded (NULL stays null): `.` is none. */
    static List<String> texts(String f) {
        List<String> out = new ArrayList<>();
        if (".".equals(f)) return out;
        for (String tok : f.split(",", -1)) out.add(text(tok));
        return out;
    }

    /** The provider selection for an op: m_id and msg_box, and with m_id NULL also date and date_sent, each
     *  `<col>=?` or `<col> IS NULL`. It does not hold the addr rows and text parts the fallback identity covers, so
     *  RecMmsApply refuses a NULL-m_id delete that matches more than one row. */
    static String where(Op o) {
        String[] v = identity(o);
        StringBuilder sb = new StringBuilder();
        for (int k = 0; k < v.length; k++) {
            if (k > 0) sb.append(" AND ");
            sb.append(COLS[k]).append(v[k] == null ? " IS NULL" : "=?");
        }
        return sb.toString();
    }

    /** The selection arguments for where(o): the non-NULL values, in the same order. */
    static String[] args(Op o) {
        List<String> a = new ArrayList<>();
        for (String s : identity(o)) if (s != null) a.add(s);
        return a.toArray(new String[0]);
    }

    /** Telephony.Mms MESSAGE_ID, MESSAGE_BOX, DATE, DATE_SENT (the column names, so this class stays java.* only). */
    static final String[] COLS = { "m_id", "msg_box", "date", "date_sent" };

    /** The selection values: m_id decoded and msg_box, plus date and date_sent when m_id is NULL. */
    private static String[] identity(Op o) {
        String mid = text(o.mId);
        if (mid != null) return new String[]{ mid, nul(o.msgBox) };
        return new String[]{ null, nul(o.msgBox), nul(o.date), nul(o.dateSent) };
    }

    /** An integer field's value: `-` -> null, else the decimal text. */
    static String nul(String f) {
        return "-".equals(f) ? null : f;
    }
}
