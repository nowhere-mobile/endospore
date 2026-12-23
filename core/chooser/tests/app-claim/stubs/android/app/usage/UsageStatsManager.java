package android.app.usage;

/** NWP-20270103-11 test stub: queryEvents returns {@link #events} ({pkg, type, wall ms} rows), null, or throws. */
public class UsageStatsManager {
    public final java.util.List<Object[]> events = new java.util.ArrayList<>();
    public boolean answerNull, fail;
    public int queries;
    public long lastBegin = -1, lastEnd = -1;

    public UsageEvents queryEvents(long begin, long end) {
        queries++;
        lastBegin = begin;
        lastEnd = end;
        if (fail) throw new SecurityException("stub");
        return answerNull ? null : new UsageEvents(new java.util.ArrayList<>(events));
    }
}
