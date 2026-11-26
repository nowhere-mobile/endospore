package android.content;

/** Host stub (NWP-20261217-22 suite). stubSticky stands in for the platform's pending-result sticky flag. */
public abstract class BroadcastReceiver {
    public boolean stubSticky;
    public abstract void onReceive(Context c, Intent i);
    public final boolean isInitialStickyBroadcast() { return stubSticky; }
}
