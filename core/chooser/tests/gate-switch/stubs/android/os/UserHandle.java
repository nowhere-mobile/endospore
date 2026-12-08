package android.os;

public final class UserHandle {
    public static final UserHandle SYSTEM = new UserHandle();
    public static int me = 10;
    public static int myUserId() { return me; }
}
