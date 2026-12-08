package android.os;

/** Test stub: the serial and creation time the cases set. */
public class UserManager {
    public long serial = 12, created = 1700;
    public long getSerialNumberForUser(UserHandle u) { return serial; }
    public long getUserCreationTime(UserHandle u) { return created; }
}
