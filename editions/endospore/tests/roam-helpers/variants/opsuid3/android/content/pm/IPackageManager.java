package android.content.pm;

// roam-helpers fake variant (NWP-20270104-06): only the older getPackageUid(String packageName, int flags, int userId).
public interface IPackageManager {
    int getPackageUid(String packageName, int flags, int userId);

    abstract class Stub {
        public static IPackageManager asInterface(android.os.IBinder b) {
            return (IPackageManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
