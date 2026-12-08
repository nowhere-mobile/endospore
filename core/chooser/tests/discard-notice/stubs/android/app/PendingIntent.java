package android.app;

public class PendingIntent {
    public static final int FLAG_UPDATE_CURRENT = 0x08000000;
    public static final int FLAG_IMMUTABLE = 0x04000000;
    public android.content.Intent intent;
    public int flags;

    public static PendingIntent getActivity(android.content.Context c, int code, android.content.Intent i, int flags) {
        PendingIntent p = new PendingIntent();
        p.intent = i;
        p.flags = flags;
        return p;
    }
}
