package android.util;

/** A stub for test-gate-b3-java.sh: records each warning. */
public final class Log {
    public static final java.util.List<String> warned = new java.util.ArrayList<>();
    public static int w(String tag, String msg, Throwable t) { warned.add(tag + "|" + msg + "|" + (t != null)); return 0; }
}
