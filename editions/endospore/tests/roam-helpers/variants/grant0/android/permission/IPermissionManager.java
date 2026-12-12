package android.permission;

// roam-helpers fake variant (NWP-20261227-14): no grantRuntimePermission form np.GrantPerms knows.
public interface IPermissionManager {
    void grantRuntimePermission(String packageName, String permissionName, long userId);

    abstract class Stub {
        public static IPermissionManager asInterface(android.os.IBinder b) {
            return (IPermissionManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
