package android.permission;

// roam-helpers fake (NWP-20261227-14): the one method np.GrantPerms calls, with the Android 15 signature
// (packageName, permissionName, persistentDeviceId, userId). variants/grant3 and variants/grant0 replace this file for
// the older 3-argument form and for neither.
// NWP-20261228-14: and the two methods of the helper's declines mode, each in BOTH arities (the Android 15 form with the
// persistentDeviceId and the older form without it), so the cases prove the helper prefers the Android 15 form.
// variants/decl6 has only the older forms, variants/decl0 no updatePermissionFlags, variants/declr0 no
// revokeRuntimePermission.
public interface IPermissionManager {
    void grantRuntimePermission(String packageName, String permissionName, String persistentDeviceId, int userId);

    void updatePermissionFlags(String packageName, String permissionName, int flagMask, int flagValues,
            boolean checkAdjustPolicyFlagPermission, String persistentDeviceId, int userId);

    void updatePermissionFlags(String packageName, String permissionName, int flagMask, int flagValues,
            boolean checkAdjustPolicyFlagPermission, int userId);

    void revokeRuntimePermission(String packageName, String permissionName, String persistentDeviceId, int userId,
            String reason);

    void revokeRuntimePermission(String packageName, String permissionName, int userId, String reason);

    abstract class Stub {
        public static IPermissionManager asInterface(android.os.IBinder b) {
            return (IPermissionManager) ((android.os.FakeBinder) b).impl;
        }
    }
}
