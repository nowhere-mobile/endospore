package android.permission;

// roam-helpers fake variant (NWP-20261228-14): no updatePermissionFlags form np.GrantPerms knows (a revoke form and the
// grant form exist).
public interface IPermissionManager {
    void grantRuntimePermission(String packageName, String permissionName, String persistentDeviceId, int userId);

    void updatePermissionFlags(String packageName, String permissionName, int flagMask, int flagValues, int userId);

    void revokeRuntimePermission(String packageName, String permissionName, String persistentDeviceId, int userId,
            String reason);

    abstract class Stub {
        public static IPermissionManager asInterface(android.os.IBinder b) {
            return (IPermissionManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
