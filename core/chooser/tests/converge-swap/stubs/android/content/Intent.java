package android.content;
public class Intent {
    public static final int FLAG_INCLUDE_STOPPED_PACKAGES = 0x20;
    public Class<?> cls; public int flags; public java.util.Map<String, Object> extras = new java.util.HashMap<>();
    public Intent() {}
    public Intent(Context c, Class<?> k) { cls = k; }
    public Intent addFlags(int f) { flags |= f; return this; }
    public Intent putExtra(String k, boolean v) { extras.put(k, v); return this; }
    public boolean getBooleanExtra(String k, boolean d) { Object v = extras.get(k); return v instanceof Boolean ? (Boolean) v : d; }
}
