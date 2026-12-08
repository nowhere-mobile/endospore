package android.os;

public final class SystemClock {
    public static long now = 1_000_000L;
    public static long uptimeMillis() { return now; }
}
