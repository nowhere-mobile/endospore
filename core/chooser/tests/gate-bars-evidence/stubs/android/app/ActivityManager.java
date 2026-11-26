package android.app;

/** Host stub (NWP-20261217-22 suite): getLockTaskModeState returns state, or throws when broken. */
public class ActivityManager {
    public int state;
    public boolean broken;
    public int getLockTaskModeState() {
        if (broken) throw new SecurityException("stub");
        return state;
    }
}
