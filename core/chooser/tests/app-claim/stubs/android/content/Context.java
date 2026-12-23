package android.content;

/** NWP-20270102-18 test stub: only what CredentialService.announceHolds calls (NWP-20270103-11: and its usage manager). */
public class Context {
    public java.io.File filesDir;
    public Object notificationManager;
    public android.content.pm.PackageManager packageManager;
    public Object usageStatsManager;

    public java.io.File getFilesDir() { return filesDir; }

    public <T> T getSystemService(Class<T> c) {
        if (c == android.app.usage.UsageStatsManager.class) return c.cast(usageStatsManager);
        return c.cast(notificationManager);
    }

    public android.content.pm.PackageManager getPackageManager() { return packageManager; }
}
