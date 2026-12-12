package android.os;

/**
 * Test stand-in: post runs the task at once, on the caller's thread. postDelayed and removeCallbacks exist only so
 * ChooserSignal.mainScheduler compiles; no case calls them (ChooserSignalCases drives a fake Scheduler).
 */
public class Handler {
    public Handler(Looper l) {}
    public boolean post(Runnable r) { r.run(); return true; }
    public boolean postDelayed(Runnable r, long delayMs) { throw new UnsupportedOperationException("not modelled"); }
    public void removeCallbacks(Runnable r) { throw new UnsupportedOperationException("not modelled"); }
}
