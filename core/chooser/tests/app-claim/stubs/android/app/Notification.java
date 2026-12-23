package android.app;

/** NWP-20270102-18 test stub: keeps what the builder was given. */
public class Notification {
    public String channel;
    public CharSequence title;
    public CharSequence text;
    public boolean autoCancel;

    public static class Style { }

    public static class BigTextStyle extends Style {
        public BigTextStyle bigText(CharSequence s) { return this; }
    }

    public static class Builder {
        private final Notification n = new Notification();

        public Builder(android.content.Context ctx, String channel) { n.channel = channel; }

        public Builder setSmallIcon(int icon) { return this; }

        public Builder setContentTitle(CharSequence s) { n.title = s; return this; }

        public Builder setContentText(CharSequence s) { n.text = s; return this; }

        public Builder setStyle(Style s) { return this; }

        public Builder setAutoCancel(boolean b) { n.autoCancel = b; return this; }

        public Notification build() { return n; }
    }
}
