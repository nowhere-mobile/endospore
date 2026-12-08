package android.os;

/** Test stand-in: a fixed clock when {@link #fixed} is 0 or more (InCallRoundTripCases sets it), else monotonic time. */
public final class SystemClock {
    public static long fixed = -1L;
    public static long elapsedRealtime() { return fixed >= 0 ? fixed : System.nanoTime() / 1_000_000L; }
}
