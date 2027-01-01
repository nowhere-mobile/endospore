package android.content;

/** Test stub: the lifted record writers ask a Context for its files dir, and the lifted reconcile (NWP-20270107-21) for
 *  its PackageManager and its own package name too. */
public class Context {
    private final java.io.File filesDir;
    public final android.content.pm.PackageManager pm = new android.content.pm.PackageManager();
    public Context(java.io.File filesDir) { this.filesDir = filesDir; }
    public java.io.File getFilesDir() { return filesDir; }
    public android.content.pm.PackageManager getPackageManager() { return pm; }
    public String getPackageName() { return "com.nowhere.chooser"; }
}
