package android.content;

/** Test stub: records each broadcast's user (throws when {@link #failSend} is set); serves the no-backup dir, the
 *  notification and user services and the package manager the receiver cases set. */
public class Context {
    public static final java.util.List<Integer> SENT = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static volatile boolean failSend;

    public java.io.File noBackup;
    public android.app.NotificationManager nm = new android.app.NotificationManager();
    public android.os.UserManager um = new android.os.UserManager();
    public android.content.pm.PackageManager pm = new android.content.pm.PackageManager();

    public void sendBroadcastAsUser(Intent intent, android.os.UserHandle user) {
        if (failSend) throw new SecurityException("stub: send refused");
        if (intent.target == null) throw new IllegalStateException("stub: an implicit broadcast");
        SENT.add(user.id);
    }

    public Context getApplicationContext() { return this; }
    public boolean failDir; // getNoBackupFilesDir throws: the receiver's read fails
    public java.io.File getNoBackupFilesDir() {
        if (failDir) throw new IllegalStateException("stub: no dir");
        return noBackup;
    }
    public String getPackageName() { return "com.nowhere.chooser"; }
    public android.content.pm.PackageManager getPackageManager() { return pm; }

    @SuppressWarnings("unchecked")
    public <T> T getSystemService(Class<T> c) {
        if (c == android.app.NotificationManager.class) return (T) nm;
        if (c == android.os.UserManager.class) return (T) um;
        return null;
    }
}
