package android.content;

/** Test stub: an explicit intent remembers its target class or class name. */
public class Intent {
    public static final int FLAG_INCLUDE_STOPPED_PACKAGES = 0x20;
    public static final int FLAG_ACTIVITY_NEW_TASK = 0x10000000;
    public static final int FLAG_ACTIVITY_SINGLE_TOP = 0x20000000;
    public Class<?> target;
    public String className;
    public int flags;

    public Intent() {}
    public Intent(Context c, Class<?> cls) { target = cls; }

    public Intent addFlags(int f) { flags |= f; return this; }
    public Intent setClassName(Context c, String name) { className = name; return this; }
}
