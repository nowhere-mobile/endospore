package android.app;

/** NWP-20270102-18 test stub: records every call, in order, as one line each. */
public class NotificationManager {
    public static final int IMPORTANCE_DEFAULT = 3;

    public final java.util.List<String> events = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    /** When true, notify() throws before it records anything. */
    public volatile boolean failNotify;
    /** notify() of this tag throws before it records anything (RF-006: a post that fails after another succeeded). */
    public volatile String failNotifyOn;
    /** cancel() of a tag in this set throws before it records anything (RF-006). */
    public final java.util.Set<String> failCancel = java.util.Collections.synchronizedSet(new java.util.HashSet<>());

    public void createNotificationChannel(NotificationChannel c) {
        events.add("channel:" + c.id + ":" + c.name + ":" + c.importance);
    }

    public void notify(String tag, int id, Notification n) {
        if (failNotify || tag.equals(failNotifyOn)) throw new RuntimeException("notify refused");
        events.add("notify:" + tag + ":" + n.title + ":" + n.channel + ":" + n.autoCancel);
    }

    public void cancel(String tag, int id) {
        if (failCancel.contains(tag)) throw new RuntimeException("cancel refused");
        events.add("cancel:" + tag);
    }
}
