package android.content.pm;

/** Test stub: the labels the cases install. */
public class PackageManager {
    public static class NameNotFoundException extends Exception {
        public NameNotFoundException(String n) { super(n); }
    }

    public final java.util.Map<String, String> labels = new java.util.HashMap<>();

    public ApplicationInfo getApplicationInfo(String pkg, int flags) throws NameNotFoundException {
        if (!labels.containsKey(pkg)) throw new NameNotFoundException(pkg);
        ApplicationInfo ai = new ApplicationInfo();
        ai.packageName = pkg;
        return ai;
    }

    public CharSequence getApplicationLabel(ApplicationInfo ai) { return labels.get(ai.packageName); }
}
