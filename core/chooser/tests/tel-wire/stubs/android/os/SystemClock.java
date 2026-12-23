package android.os;

/** Test stand-in for android.os.SystemClock: a clock the cases set and advance. */
public final class SystemClock {
    private static long now = 1_000_000L;

    private SystemClock() {}

    public static long elapsedRealtime() { return now; }

    public static void set(long ms) { now = ms; }

    public static void advance(long ms) { now += ms; }

    // NWP-20270102-09, the review finding RF-002: a sleep the phone spends partly suspended. Thread.sleep counts only
    // awake time and elapsedRealtime counts both, so the next sleep moves this clock on by its own length PLUS the
    // suspension, once. longestSleep and sleeps record what the lifted code asked for.
    private static long suspendNext;
    public static long longestSleep;
    public static int sleeps;

    public static void suspendDuringNextSleep(long ms) { suspendNext = ms; }

    public static void resetSleeps() { suspendNext = 0; longestSleep = 0; sleeps = 0; }

    /** run.sh turns the lifted TelArrival's Thread.sleep into this: the wait moves the clock on and returns at once.
     *  It declares InterruptedException so the lifted catch blocks still compile. */
    public static void sleep(long ms) throws InterruptedException {
        now += ms + suspendNext;
        suspendNext = 0;
        sleeps++;
        if (ms > longestSleep) longestSleep = ms;
    }
}
