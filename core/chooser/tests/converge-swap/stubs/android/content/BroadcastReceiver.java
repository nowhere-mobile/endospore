package android.content;
public abstract class BroadcastReceiver {
    public static final java.util.List<PendingResult> RESULTS = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static class PendingResult {
        public volatile boolean finished;
        public void finish() { finished = true; }
    }
    public final PendingResult goAsync() { PendingResult p = new PendingResult(); RESULTS.add(p); return p; }
    public abstract void onReceive(Context c, Intent i);
}
