package android.content.pm;

/** NWP-20270102-18 test stub: a package is installed when it has a label. */
public class PackageManager {
    public static class NameNotFoundException extends Exception { }

    public final java.util.Map<String, String> labels = new java.util.HashMap<>();

    public ApplicationInfo getApplicationInfo(String pkg, int flags) throws NameNotFoundException {
        if (!labels.containsKey(pkg)) throw new NameNotFoundException();
        ApplicationInfo a = new ApplicationInfo();
        a.packageName = pkg;
        return a;
    }

    public CharSequence getApplicationLabel(ApplicationInfo a) { return labels.get(a.packageName); }
}
