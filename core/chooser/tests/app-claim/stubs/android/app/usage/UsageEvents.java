package android.app.usage;

/** NWP-20270103-11 test stub: the rows {pkg, type, wall ms} UsageStatsManager.queryEvents was given. */
public class UsageEvents {
    final java.util.List<Object[]> rows;
    int i;

    UsageEvents(java.util.List<Object[]> rows) { this.rows = rows; }

    public boolean hasNextEvent() { return i < rows.size(); }

    public boolean getNextEvent(Event e) {
        Object[] r = rows.get(i++);
        e.pkg = (String) r[0];
        e.type = (Integer) r[1];
        e.ms = (Long) r[2];
        return true;
    }

    public static final class Event {
        String pkg;
        int type;
        long ms;

        public Event() {}

        public String getPackageName() { return pkg; }

        public int getEventType() { return type; }

        public long getTimeStamp() { return ms; }
    }
}
