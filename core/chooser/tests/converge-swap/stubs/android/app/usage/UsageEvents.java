package android.app.usage;
public class UsageEvents {
    final java.util.List<Object[]> rows; int i;
    UsageEvents(java.util.List<Object[]> rows) { this.rows = rows; }
    public boolean hasNextEvent() { return i < rows.size(); }
    public boolean getNextEvent(Event e) { Object[] r = rows.get(i++); e.pkg = (String) r[0]; e.cls = (String) r[1]; e.type = (Integer) r[2]; return true; }
    public static final class Event {
        String pkg, cls; int type;
        public Event() {}
        public String getPackageName() { return pkg; }
        public String getClassName() { return cls; }
        public int getEventType() { return type; }
    }
}
