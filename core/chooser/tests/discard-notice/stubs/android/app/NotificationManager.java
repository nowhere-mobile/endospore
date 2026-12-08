package android.app;

/** Test stub: records each posted notification; throws when {@link #fail} is set. */
public class NotificationManager {
    public static final int IMPORTANCE_DEFAULT = 3;
    public final java.util.List<Notification> posted = new java.util.ArrayList<>();
    public final java.util.List<String> tags = new java.util.ArrayList<>();
    public final java.util.List<NotificationChannel> channels = new java.util.ArrayList<>();
    public boolean fail;

    public void createNotificationChannel(NotificationChannel ch) { channels.add(ch); }

    public void notify(String tag, int id, Notification n) {
        if (fail) throw new SecurityException("stub: post refused");
        tags.add(tag);
        posted.add(n);
    }
}
