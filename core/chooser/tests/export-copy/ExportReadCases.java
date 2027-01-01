package com.nowhere.chooser;

/**
 * NWP-20270107-22: the export's two readers that Android can refuse in silence, EXECUTED. run-reads.sh replaces the
 * line MEMBERS below with ProfileActivity's own readRefused, buildSmsXml and buildCallLogXml, cut from the source under
 * test, and compiles this file with the real ExportXml.java. Each case prints "  ok   <case>" or "FAIL <case>".
 */
public class ExportReadCases {
    // ---- stand-ins for the Android types the members name. `android` is a class here, not a package: a type in scope
    // is found before a package of the same name, so the members' fully qualified names resolve to it.
    static class android {
        static class provider {
            static class CallLog {
                static class Calls {
                    static final String NUMBER = "number", DATE = "date", DURATION = "duration", TYPE = "type";
                    static final Uri CONTENT_URI = new Uri();
                }
            }
        }
    }
    static class Manifest {
        static class permission { static final String READ_SMS = "READ_SMS", READ_CALL_LOG = "READ_CALL_LOG"; }
    }
    static class PackageManager { static final int PERMISSION_GRANTED = 0; }
    static class Uri { static Uri parse(String s) { return new Uri(); } }

    static class UserManager {
        static final String DISALLOW_SMS = "no_sms", DISALLOW_OUTGOING_CALLS = "no_outgoing_calls";
        final java.util.Set<String> set = new java.util.HashSet<>();
        boolean throwing;
        int asked;
        boolean hasUserRestriction(String r) {
            asked++;
            if (throwing) throw new IllegalStateException("no answer");
            return set.contains(r);
        }
    }

    static class Cursor implements AutoCloseable {
        final String[] cols;
        int left;
        Cursor(String[] cols, int rows) { this.cols = cols; left = rows; }
        boolean moveToNext() { return left-- > 0; }
        int getColumnIndex(String c) { return java.util.Arrays.asList(cols).indexOf(c); }
        String getString(int i) { return cols[i]; }
        long getLong(int i) { return 7L; }
        int getInt(int i) { return 1; }
        public void close() {}
    }

    /** Counts its queries, and answers as Android does: an empty cursor, no error, when the read is refused. */
    static class ContentResolver {
        int queries, rows;
        boolean nullCursor, refuse;
        Cursor query(Uri u, String[] cols, String sel, String[] args, String order) {
            queries++;
            return nullCursor ? null : new Cursor(cols, refuse ? 0 : rows);
        }
    }

    // ---- the session the members run in
    final UserManager um = new UserManager();
    final ContentResolver cr = new ContentResolver();
    boolean granted = true;

    int checkSelfPermission(String p) { return granted ? 0 : -1; }
    ContentResolver getContentResolver() { return cr; }
    <T> T getSystemService(Class<T> c) { return c.cast(um); }

    // MEMBERS

    static int fails = 0;

    static void eq(String name, String want, String got) {
        if (want.equals(got)) System.out.println("  ok   " + name);
        else { System.out.println("FAIL " + name + " -- want " + want + ", got " + got); fails++; }
    }

    /** One read: "count / out[1]", whether bytes came back, how often the provider was queried. */
    void read(boolean texts, String name, String want, boolean bytes, int queries) {
        String own = texts ? UserManager.DISALLOW_SMS : UserManager.DISALLOW_OUTGOING_CALLS;
        cr.refuse = um.set.contains(own);
        int[] out = {-1, 0};
        byte[] b = texts ? buildSmsXml(out) : buildCallLogXml(out);
        String n = (texts ? "texts, " : "calls, ") + name;
        eq(n + ": count / out[1]", want, out[0] + " / " + out[1]);
        eq(n + ": bytes", String.valueOf(bytes), String.valueOf(b != null));
        eq(n + ": queries", String.valueOf(queries), String.valueOf(cr.queries));
    }

    public static void main(String[] a) {
        for (boolean texts : new boolean[] { true, false }) {
            String own = texts ? UserManager.DISALLOW_SMS : UserManager.DISALLOW_OUTGOING_CALLS;
            String other = texts ? UserManager.DISALLOW_OUTGOING_CALLS : UserManager.DISALLOW_SMS;
            ExportReadCases s = new ExportReadCases();
            s.cr.rows = 2;
            s.read(texts, "two rows", "2 / 0", true, 1);

            s = new ExportReadCases();
            s.cr.rows = 2;
            s.um.set.add(own);
            s.read(texts, "its own restriction", "0 / 2", false, 0);

            s = new ExportReadCases();
            s.cr.rows = 2;
            s.um.set.add(other);
            s.read(texts, "only the other kind's restriction", "2 / 0", true, 1);

            s = new ExportReadCases();
            s.read(texts, "empty, nothing refused", "0 / 0", false, 1);

            s = new ExportReadCases();
            s.cr.rows = 2;
            s.granted = false;
            s.um.set.add(own);
            s.read(texts, "permission denied and restricted", "0 / 0", false, 0);
            eq((texts ? "texts" : "calls") + ", permission denied and restricted: not asked", "0",
                    String.valueOf(s.um.asked));

            s = new ExportReadCases();
            s.cr.rows = 2;
            s.um.throwing = true;
            s.read(texts, "the question throws", "0 / 1", false, 0);

            s = new ExportReadCases();
            s.cr.nullCursor = true;
            s.read(texts, "a null cursor", "0 / 1", false, 1);
        }
        if (fails > 0) System.exit(1);
    }
}
