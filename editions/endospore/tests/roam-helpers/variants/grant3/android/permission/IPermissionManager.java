package android.permission;

// roam-helpers fake variant (NWP-20261227-14): the pre-Android-15 3-argument grantRuntimePermission only.
public interface IPermissionManager {
    void grantRuntimePermission(String packageName, String permissionName, int userId);

    abstract class Stub {
        public static IPermissionManager asInterface(android.os.IBinder b) {
            return (IPermissionManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
