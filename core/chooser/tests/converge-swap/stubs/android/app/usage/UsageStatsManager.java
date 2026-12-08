package android.app.usage;
public class UsageStatsManager {
    /** {pkg, cls, type} rows the next query returns. */
    public static volatile java.util.List<Object[]> events = new java.util.ArrayList<>();
    public static volatile long lastSince = -1;
    public UsageEvents queryEvents(long since, long end) { lastSince = since; return new UsageEvents(new java.util.ArrayList<>(events)); }
}
