package android.content;

/** Test stub: goAsync hands out a PendingResult that counts its finish() calls. */
public abstract class BroadcastReceiver {
    public static final java.util.concurrent.atomic.AtomicInteger FINISHED = new java.util.concurrent.atomic.AtomicInteger();

    public static class PendingResult {
        public void finish() { FINISHED.incrementAndGet(); }
    }

    public final PendingResult goAsync() { return new PendingResult(); }

    public abstract void onReceive(Context ctx, Intent intent);
}
