package android.util;

/** NWP-20270102-18 test stub: keeps every message, so a case can read what was logged. */
public final class Log {
    public static final java.util.List<String> lines = java.util.Collections.synchronizedList(new java.util.ArrayList<>());

    public static int i(String tag, String msg) { lines.add("I " + msg); return 0; }

    public static int w(String tag, String msg) { lines.add("W " + msg); return 0; }

    public static int w(String tag, String msg, Throwable t) { lines.add("W " + msg); return 0; }
}
