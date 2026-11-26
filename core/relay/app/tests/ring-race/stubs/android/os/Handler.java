package android.os;

/** Test stand-in: post runs the task at once, on the caller's thread. */
public class Handler {
    public Handler(Looper l) {}
    public boolean post(Runnable r) { r.run(); return true; }
}
