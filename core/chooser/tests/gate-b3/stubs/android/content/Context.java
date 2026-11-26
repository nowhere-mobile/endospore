package android.content;

/** A stub for test-gate-b3-java.sh: only what GateClock and GateFonts call. */
public class Context {
    public android.content.res.Resources resources = new android.content.res.Resources();
    public String packageName = "com.nowhere.chooser";
    public android.content.res.Resources getResources() { return resources; }
    public String getPackageName() { return packageName; }
}
