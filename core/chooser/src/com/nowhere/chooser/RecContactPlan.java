package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.regex.Pattern;

/** NWP-20261229-05 (convergence slice 5, the chooser's contact half; docs/multi-device-convergence.md 8, 10 row 5): the
 *  contact plan the login daemon serves at GET-REC-RECORD-PLAN for the kind contact, parsed. RecSmsPlan's twin: the
 *  agent owns the merge (which contacts exist, which were deleted, which rows a contact holds); the chooser only
 *  applies its answer through ContactsContract (RecContactApply). PURE: java.* only, so test-rec-call-plan-java.sh
 *  compiles and runs it under javac.
 *
 *  The wire (pinned, the same as the agent's): `NONE`, `ERR`, or `OK <n>`, n lines and `END`; n counts EVERY line, the
 *  `+` lines included. TAB-separated; nid is the id row's DATA1 bytes as lower-case hex, one byte at least:
 *    d <nid>                       delete the local contact holding this id
 *    r <nid> <k>                   replace that contact's rows with the k `+` lines that follow
 *    i <nid> <k>                   insert a contact with this id and the k `+` lines that follow
 *    + <mimetype> <data1> ... <data15>   one data row, the fields of a contacts-rows d line (lower-case hex of the
 *                                  stored bytes, `x` empty, `-` NULL), in its byte order
 *  Ops come in the order d, r, i. A `+` line is never a row of the private id or the group-membership mimetype (the
 *  agent prints neither). Anything else -- a wrong count, a missing END, an op out of order, a k that is not the
 *  number of `+` lines after its op, a `+` line of another field count or outside an op, a field the grammar does not
 *  allow (the agent's `?` included) -- is not a plan: parse answers null and nothing is applied. */
final class RecContactPlan {
    private RecContactPlan() {}

    /** The private id row's and the group-membership row's mimetypes, and the photo row's (RecMint's values, so this
     *  class stays java.* only). */
    static final String ID_MIME = "vnd.android.cursor.item/vnd.nowhere.id";
    static final String GROUP_MIME = "vnd.android.cursor.item/group_membership";
    static final String PHOTO_MIME = "vnd.android.cursor.item/photo";

    /** The sixteen cells of a row: mimetype, data1 .. data15. data14 is index 14, data15 index 15. */
    static final int CELLS = 16;

    /** One r or i op: the nid as the wire prints it and its rows, each the sixteen wire fields. */
    static final class Rec {
        final String nid;
        final List<String[]> rows;

        Rec(String nid, List<String[]> rows) {
            this.nid = nid;
            this.rows = Collections.unmodifiableList(rows);
        }
    }

    /** A parsed plan: the nids to delete, the records to replace and to insert, each in wire order. */
    static final class Plan {
        final List<String> deletes;
        final List<Rec> replaces, inserts;

        Plan(List<String> deletes, List<Rec> replaces, List<Rec> inserts) {
            this.deletes = Collections.unmodifiableList(deletes);
            this.replaces = Collections.unmodifiableList(replaces);
            this.inserts = Collections.unmodifiableList(inserts);
        }
    }

    private static final Pattern HEADER = Pattern.compile("OK (0|[1-9][0-9]{0,8})");
    private static final Pattern COUNT = Pattern.compile("0|[1-9][0-9]{0,8}");
    private static final Pattern HEX = Pattern.compile("([0-9a-f]{2})+");

    /** The plan in `reply` (the daemon's reply lines, the header first), or null: no reply,
     *  `NONE`, `ERR`, or anything the wire does not allow. Null means apply nothing. */
    static Plan parse(List<String> reply) {
        if (reply == null || reply.isEmpty()) return null;
        String head = reply.get(0);
        if (head == null || !HEADER.matcher(head).matches()) return null;
        int n = Integer.parseInt(head.substring(3));
        if (reply.size() != n + 2) return null;
        if (!"END".equals(reply.get(n + 1))) return null;
        List<String> deletes = new ArrayList<>();
        List<Rec> replaces = new ArrayList<>(), inserts = new ArrayList<>();
        int rank = 0;
        int j = 1;
        while (j <= n) {
            String line = reply.get(j++);
            if (line == null) return null;
            String[] f = line.split("\t", -1);
            if (f[0].length() != 1) return null;
            char kind = f[0].charAt(0);
            int r = kind == 'd' ? 0 : kind == 'r' ? 1 : kind == 'i' ? 2 : -1;
            if (r < 0) return null; // an unknown op, or a `+` line outside an op
            if (r < rank) return null;
            rank = r;
            if (f.length != (r == 0 ? 2 : 3) || !HEX.matcher(f[1]).matches()) return null;
            if (r == 0) {
                deletes.add(f[1]);
                continue;
            }
            if (!COUNT.matcher(f[2]).matches()) return null;
            int k = Integer.parseInt(f[2]);
            List<String[]> rows = new ArrayList<>();
            while (j <= n && reply.get(j) != null && reply.get(j).startsWith("+")) {
                String[] row = row(reply.get(j++));
                if (row == null) return null;
                rows.add(row);
            }
            if (rows.size() != k) return null;
            (r == 1 ? replaces : inserts).add(new Rec(f[1], rows));
        }
        return new Plan(deletes, replaces, inserts);
    }

    /** One `+` line's sixteen fields, or null when it is not one. */
    private static String[] row(String line) {
        String[] f = line.split("\t", -1);
        if (f.length != 17 || !"+".equals(f[0])) return null;
        String[] cells = Arrays.copyOfRange(f, 1, 17);
        for (String c : cells) if (!field(c)) return null;
        String mime = text(cells[0]);
        if (ID_MIME.equals(mime) || GROUP_MIME.equals(mime)) return null;
        return cells;
    }

    private static boolean field(String s) {
        return "x".equals(s) || "-".equals(s) || HEX.matcher(s).matches();
    }

    /** A validated field's bytes: hex -> its bytes, `x` -> empty, `-` -> null. */
    static byte[] blob(String f) {
        if ("-".equals(f)) return null;
        if ("x".equals(f)) return new byte[0];
        byte[] b = new byte[f.length() / 2];
        for (int k = 0; k < b.length; k++) b[k] = (byte) Integer.parseInt(f.substring(2 * k, 2 * k + 2), 16);
        return b;
    }

    /** A validated field as provider text: hex -> its UTF-8 text, `x` -> "", `-` -> null. */
    static String text(String f) {
        byte[] b = blob(f);
        return b == null ? null : new String(b, StandardCharsets.UTF_8);
    }

    /** A record row's sixteen cells as bytes, the way RecMintApply reads a local row's. */
    static byte[][] cells(String[] row) {
        byte[][] c = new byte[CELLS][];
        for (int k = 0; k < CELLS; k++) c[k] = blob(row[k]);
        return c;
    }

    /** Whether a row's mimetype cell is the private id or a group membership: rows a replace never touches. */
    static boolean isPrivate(byte[] mime) {
        return Arrays.equals(mime, ID_MIME.getBytes(StandardCharsets.UTF_8))
                || Arrays.equals(mime, GROUP_MIME.getBytes(StandardCharsets.UTF_8));
    }

    /** What a replace changes: the local rows no record row matches (to delete) and the record rows no kept local row
     *  matches (to insert), each by its index, ascending. */
    static final class Diff {
        final int[] dropLocal, addRecord;

        Diff(int[] dropLocal, int[] addRecord) {
            this.dropLocal = dropLocal;
            this.addRecord = addRecord;
        }
    }

    /** The multiset difference of local and record rows, each sixteen cells. Every cell compares by its bytes, NULL
     *  only with NULL; a photo row's data14 is NULL on both sides (contacts-rows prints it so; the provider sets it).
     *  Each local row matches at most one record row and each record row at most one local row, so a row held twice
     *  is kept twice. Neither list is changed. */
    static Diff diff(List<byte[][]> local, List<byte[][]> record) {
        List<byte[][]> l = norm(local), r = norm(record);
        boolean[] used = new boolean[r.size()];
        List<Integer> drop = new ArrayList<>();
        for (int a = 0; a < l.size(); a++) {
            int hit = -1;
            for (int b = 0; b < r.size() && hit < 0; b++) {
                if (!used[b] && Arrays.deepEquals(l.get(a), r.get(b))) hit = b;
            }
            if (hit < 0) drop.add(a);
            else used[hit] = true;
        }
        List<Integer> add = new ArrayList<>();
        for (int b = 0; b < r.size(); b++) if (!used[b]) add.add(b);
        return new Diff(ints(drop), ints(add));
    }

    /** Copies of the rows with a photo row's data14 as NULL. */
    private static List<byte[][]> norm(List<byte[][]> rows) {
        byte[] photo = PHOTO_MIME.getBytes(StandardCharsets.UTF_8);
        List<byte[][]> out = new ArrayList<>();
        for (byte[][] row : rows) {
            byte[][] c = row.clone();
            if (Arrays.equals(c[0], photo)) c[14] = null;
            out.add(c);
        }
        return out;
    }

    private static int[] ints(List<Integer> l) {
        int[] a = new int[l.size()];
        for (int k = 0; k < a.length; k++) a[k] = l.get(k);
        return a;
    }
}
