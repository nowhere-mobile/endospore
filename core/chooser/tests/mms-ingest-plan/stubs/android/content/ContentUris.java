package android.content;

public final class ContentUris {
    public static long parseId(android.net.Uri u) {
        String s = u.toString();
        return Long.parseLong(s.substring(s.lastIndexOf('/') + 1));
    }
}
