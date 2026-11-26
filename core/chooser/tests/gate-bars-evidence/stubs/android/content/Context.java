package android.content;

/** Host stub (NWP-20261217-22 suite): the members GateBarsEvidence uses, with what the cases need to watch. */
public class Context {
    public static final String ACTIVITY_SERVICE = "activity";
    public static final int RECEIVER_NOT_EXPORTED = 4;
    public Context app = this;
    public Object activity;
    public final java.util.List<BroadcastReceiver> receivers = new java.util.ArrayList<>();
    public final java.util.List<Integer> flags = new java.util.ArrayList<>();
    public final java.util.List<String> actions = new java.util.ArrayList<>();
    public Context getApplicationContext() { return app; }
    public Object getSystemService(String name) { return ACTIVITY_SERVICE.equals(name) ? activity : null; }
    public Intent registerReceiver(BroadcastReceiver r, IntentFilter f) { return registerReceiver(r, f, -1); }
    public Intent registerReceiver(BroadcastReceiver r, IntentFilter f, int flag) {
        receivers.add(r);
        flags.add(flag);
        actions.add(f.action);
        return null;
    }
}
