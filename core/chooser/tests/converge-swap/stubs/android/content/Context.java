package android.content;
public class Context {
    public static volatile int interactive = 1; // 1 on, 0 off, -1 no PowerManager
    public static volatile boolean usage = true; // false: no UsageStatsManager
    public static volatile long serial = 7, created = 1000;
    public static volatile java.io.File noBackup;
    public static final java.util.List<String> SENT = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public Context getApplicationContext() { return this; }
    public java.io.File getNoBackupFilesDir() { return noBackup; }
    public void sendBroadcastAsUser(Intent i, android.os.UserHandle h) {
        SENT.add(i.cls.getSimpleName() + " " + h.id);
    }
    @SuppressWarnings("unchecked")
    public <T> T getSystemService(Class<T> c) {
        if (c == android.os.PowerManager.class) return interactive < 0 ? null : (T) new android.os.PowerManager(interactive == 1);
        if (c == android.app.usage.UsageStatsManager.class) return usage ? (T) new android.app.usage.UsageStatsManager() : null;
        if (c == android.os.UserManager.class) return (T) new android.os.UserManager(serial, created);
        return null;
    }
}
