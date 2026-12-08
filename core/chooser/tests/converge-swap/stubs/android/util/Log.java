package android.util;
public class Log {
    public static final java.util.List<String> LINES = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static int i(String t, String m) { LINES.add(m); return 0; }
    public static int w(String t, String m) { LINES.add(m); return 0; }
    public static int w(String t, String m, Throwable e) { LINES.add(m + " " + e); return 0; }
    public static int e(String t, String m) { LINES.add(m); return 0; }
}
