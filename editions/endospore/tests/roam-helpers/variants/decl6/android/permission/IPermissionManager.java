package android.permission;

// roam-helpers fake variant (NWP-20261228-14): the pre-Android-15 forms of the declines mode's two methods only (no
// persistentDeviceId): updatePermissionFlags with 6 arguments, revokeRuntimePermission with 4.
public interface IPermissionManager {
    void grantRuntimePermission(String packageName, String permissionName, String persistentDeviceId, int userId);

    void updatePermissionFlags(String packageName, String permissionName, int flagMask, int flagValues,
            boolean checkAdjustPolicyFlagPermission, int userId);

    void revokeRuntimePermission(String packageName, String permissionName, int userId, String reason);

    abstract class Stub {
        public static IPermissionManager asInterface(android.os.IBinder b) {
            return (IPermissionManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
