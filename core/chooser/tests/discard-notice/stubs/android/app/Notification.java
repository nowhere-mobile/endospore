package android.app;

/** Test stub: the fields the cases read. */
public class Notification {
    public String channel, title, text;
    public PendingIntent intent;
    public boolean onlyAlertOnce, autoCancel;

    public static class BigTextStyle {
        public BigTextStyle bigText(CharSequence t) { return this; }
    }

    public static class Builder {
        private final Notification n = new Notification();
        public Builder(android.content.Context c, String channel) { n.channel = channel; }
        public Builder setSmallIcon(int icon) { return this; }
        public Builder setContentTitle(CharSequence t) { n.title = t.toString(); return this; }
        public Builder setContentText(CharSequence t) { n.text = t.toString(); return this; }
        public Builder setStyle(BigTextStyle s) { return this; }
        public Builder setContentIntent(PendingIntent pi) { n.intent = pi; return this; }
        public Builder setOnlyAlertOnce(boolean b) { n.onlyAlertOnce = b; return this; }
        public Builder setAutoCancel(boolean b) { n.autoCancel = b; return this; }
        public Notification build() { return n; }
    }
}
