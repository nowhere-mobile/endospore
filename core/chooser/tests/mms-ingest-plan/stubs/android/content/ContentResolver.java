package android.content;

import android.database.Cursor;
import android.net.Uri;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.TreeMap;

/** A model of the message provider: the tables pdu, addr and part. A row is its columns as text. Deleting a pdu row takes its
 *  addr and part rows with it, as the provider does. */
public class ContentResolver {
    public final Map<String, TreeMap<Long, Map<String, String>>> tables = new TreeMap<>();
    /** The app is stopped before its question number stopAt (0 is the first): nothing it asks from then on happens. */
    public int stopAt = -1;
    public int asked;
    /** Every update of a pdu row answers 0. */
    public boolean refuseNaming;
    private long next = 100;

    public TreeMap<Long, Map<String, String>> table(String t) { return tables.computeIfAbsent(t, k -> new TreeMap<>()); }

    private void ask() {
        if (stopAt >= 0 && asked >= stopAt) throw new IllegalStateException("the app was stopped");
        asked++;
    }

    private static String[] path(Uri u) { return u.toString().substring("content://".length()).split("/"); }

    /** content://mms and content://mms/N are the table pdu, content://mms/N/addr and content://mms/N/part the other two. */
    private static String name(Uri u) {
        String[] p = path(u);
        return p.length < 3 ? "pdu" : p[2];
    }

    private static boolean match(Uri u, long row, Map<String, String> r, String sel, String[] args) {
        String t = name(u);
        String[] p = path(u);
        if (p.length > 1) {
            String of = t.equals("pdu") ? Long.toString(row) : r.get(t.equals("addr") ? "msg_id" : "mid");
            if (!p[1].equals(of)) return false;
        }
        if (sel == null) return true;
        int a = 0;
        for (String c : sel.split(" AND ")) {
            if (!c.endsWith("=?")) throw new IllegalArgumentException("selection");
            if (!args[a++].equals(r.get(c.substring(0, c.length() - 2)))) return false;
        }
        return true;
    }

    public Cursor query(Uri u, String[] proj, String sel, String[] args, String sort) {
        ask();
        boolean found = false;
        for (Map.Entry<Long, Map<String, String>> e : table(name(u)).entrySet()) {
            found |= match(u, e.getKey(), e.getValue(), sel, args);
        }
        final boolean any = found;
        return new Cursor() {
            @Override public boolean moveToFirst() { return any; }
            @Override public void close() {}
        };
    }

    public Uri insert(Uri u, ContentValues v) {
        ask();
        String t = name(u);
        Map<String, String> r = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : v.m.entrySet()) r.put(e.getKey(), String.valueOf(e.getValue()));
        if (t.equals("addr")) r.put("msg_id", path(u)[1]);
        table(t).put(++next, r);
        return Uri.parse("content://mms/" + (t.equals("pdu") ? "" : t + "/") + next);
    }

    public int update(Uri u, ContentValues v, String sel, String[] args) {
        ask();
        if (refuseNaming && name(u).equals("pdu")) return 0;
        int n = 0;
        for (Map.Entry<Long, Map<String, String>> e : table(name(u)).entrySet()) {
            if (!match(u, e.getKey(), e.getValue(), sel, args)) continue;
            for (Map.Entry<String, Object> x : v.m.entrySet()) e.getValue().put(x.getKey(), String.valueOf(x.getValue()));
            n++;
        }
        return n;
    }

    public int delete(Uri u, String sel, String[] args) {
        ask();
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

    /** The bytes of a part, at content://mms/part/N. */
    public java.io.OutputStream openOutputStream(Uri u) {
        ask();
        Map<String, String> r = table("part").get(Long.parseLong(path(u)[2]));
        return new java.io.ByteArrayOutputStream() {
            @Override public void write(byte[] b) {
                ask();
                r.put("bytes", Integer.toString(b.length));
            }
        };
    }
}
