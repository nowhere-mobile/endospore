package android.permission;

// roam-helpers fake variant (NWP-20261228-14): no revokeRuntimePermission form np.GrantPerms knows (the Android 15
// updatePermissionFlags and the grant form exist).
public interface IPermissionManager {
    void grantRuntimePermission(String packageName, String permissionName, String persistentDeviceId, int userId);

    void updatePermissionFlags(String packageName, String permissionName, int flagMask, int flagValues,
            boolean checkAdjustPolicyFlagPermission, String persistentDeviceId, int userId);

    abstract class Stub {
        public static IPermissionManager asInterface(android.os.IBinder b) {
            return (IPermissionManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
