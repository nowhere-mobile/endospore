package android.os;

/** Host stub (NWP-20261217-22 suite): a clock the cases set. */
public final class SystemClock {
    public static long now;
    public static long elapsedRealtime() { return now; }
}
