package android.content.pm;

/** Test stub: the flags isBundledSystem reads. No case installs a system app, so flags stays 0. */
public class ApplicationInfo {
    public static final int FLAG_SYSTEM = 1;
    public static final int FLAG_UPDATED_SYSTEM_APP = 1 << 7;
    public int flags;
}
