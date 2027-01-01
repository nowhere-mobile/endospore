package android.content;

public class Context {
    public final ContentResolver cr = new ContentResolver();

    public ContentResolver getContentResolver() { return cr; }
}
