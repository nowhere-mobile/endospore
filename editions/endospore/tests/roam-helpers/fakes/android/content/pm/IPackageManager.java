package android.content.pm;

// roam-helpers fake (NWP-20270104-06): getPackageUid in both forms, the current (packageName, long flags, userId) and
// the older (packageName, int flags, userId), so the cases prove np.GrantPerms's ops mode prefers the current one.
// variants/opsuid3 replaces this file with the older form only. The cases' implementation holds a package -> uid table
// per user and answers -1 for a package that user does not have, as the framework does.
public interface IPackageManager {
    int getPackageUid(String packageName, long flags, int userId);

    int getPackageUid(String packageName, int flags, int userId);

    abstract class Stub {
        public static IPackageManager asInterface(android.os.IBinder b) {
            return (IPackageManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
