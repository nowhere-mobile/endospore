package android.os;
public class UserManager {
    final long serial, created;
    public UserManager(long s, long c) { serial = s; created = c; }
    public long getSerialNumberForUser(UserHandle h) { return serial; }
    public long getUserCreationTime(UserHandle h) { return created; }
}
