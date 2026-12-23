package android.app;

// roam-helpers fake (NWP-20270104-06): the two statics np.GrantPerms's ops mode resolves an op name with, as
// AppOpsService's shell `set` does. strOpToOp knows the five `android:` ops roamd's appop: allowlist restores,
// strDebugOpToOp the four debug names of roamd's foreground ops; each throws IllegalArgumentException for any other
// name, as the framework's do. The codes are AOSP's.
public final class AppOpsManager {
    public static int strOpToOp(String op) {
        switch (op) {
            case "android:write_settings":
                return 23;
            case "android:system_alert_window":
                return 24;
            case "android:get_usage_stats":
                return 43;
            case "android:request_install_packages":
                return 66;
            case "android:manage_external_storage":
                return 92;
            default:
                throw new IllegalArgumentException("Unknown operation string: " + op);
        }
    }

    public static int strDebugOpToOp(String op) {
        switch (op) {
            case "COARSE_LOCATION":
                return 0;
            case "FINE_LOCATION":
                return 1;
            case "CAMERA":
                return 26;
            case "RECORD_AUDIO":
                return 27;
            default:
                throw new IllegalArgumentException("Unknown operation string: " + op);
        }
    }
}
