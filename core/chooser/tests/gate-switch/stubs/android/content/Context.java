package android.content;

/** Records what sendBroadcastAsUser was given. */
public class Context {
    public Intent lastSent;
    public android.os.UserHandle lastTo;
    public Context getApplicationContext() { return this; }
    public void sendBroadcastAsUser(Intent i, android.os.UserHandle to) { lastSent = i; lastTo = to; }
}
