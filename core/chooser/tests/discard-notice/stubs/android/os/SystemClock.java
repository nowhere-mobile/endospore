package android.os;

/** Test stub: the cases move the clock by hand. */
public final class SystemClock {
    public static volatile long now = 1_000_000L;
    public static long elapsedRealtime() { return now; }
}
