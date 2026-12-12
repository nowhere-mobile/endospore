package np;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;

// NWP-20261227-14 (docs/backlog.md, section B "A sign-in starts a process for nearly every step, ...", step 2 (b)):
// the sign-in's runtime-permission grants in ONE process. Before this helper, roamd's grant_perms_for forked one
// `pm grant` (a `cmd` process plus a binder round trip) per permission: husky 0.5.63 read 8.9 s and 909 processes for
// that loop alone. This makes the same call `pm grant` makes, IPermissionManager.grantRuntimePermission, once per
// line, inside one app_process.
//
//   CLASSPATH=/system_ext/framework/nowhere-grantperms.jar app_process /system/bin np.GrantPerms <userId> < batch
//
// stdin: one `<pkg> <perm>` per line. stdout: for line i (1-based) `ok <i>`, or `no <i> <ExceptionSimpleName>` (an
// InvocationTargetException is unwrapped first), then the next line; exit 0 at EOF. It never prints a package, a
// permission or an exception message. A setup failure prints `ERR <token>` and exits non-zero: `ERR noservice` (exit 3)
// when ServiceManager answers null for "permissionmgr" (an SELinux find denial looks like that), `ERR nomethod` (exit
// 4) when neither grantRuntimePermission form exists, `ERR usage` (exit 2), and `ERR <exception class>` (exit 1) for
// any other setup throw. roamd takes the answer only on exit 0 and exactly one ok/no line per input line, in order;
// anything else falls back to the per-permission `pm grant` loop.
//
// Run as uid 0 by roamd. checkComponentPermission grants uid 0 every permission, so the GRANT_RUNTIME_PERMISSIONS
// check and the INTERACT_ACROSS_USERS_FULL cross-user check pass, as they do for VpnAlwaysOn (see its header).
//
// THE BUILD HOST MUST VERIFY, on the GrapheneOS tree this ships in (a desktop fake cannot):
//   1. the exact signature of IPermissionManager.grantRuntimePermission in
//      frameworks/base/core/java/android/permission/IPermissionManager.aidl. Android 15 and later take
//      (String packageName, String permissionName, String persistentDeviceId, int userId); older trees take
//      (String, String, int). This helper tries the 4-argument form first with
//      VirtualDeviceManager.PERSISTENT_DEVICE_ID_DEFAULT ("default:0"), then the 3-argument form.
//   2. that a uid 0 caller passes PermissionManagerServiceImpl's permission and cross-user checks for another user
//      (a GRANT line with the same counts as the fallback, and no `GRANT helper fallback` line in roam.log).
//   3. the service's SELinux type: "permissionmgr" is labelled permissionmgr_service in the platform's
//      service_contexts, which endospore.te lets endospore_priv find.
//
//
// NWP-20261228-14 (the same row, step 2 (c)): a second mode for the sign-in's declines pass, which forked two `pm`
// calls per declined permission (docs/product-decisions.md, 2026-10-12: declined permissions stay declined).
//
//   CLASSPATH=/system_ext/framework/nowhere-grantperms.jar app_process /system/bin np.GrantPerms <userId> declines < batch
//
// stdin: one `<pkg> <perm> <flags>` per line, flags one of user-set, user-fixed, user-set,user-fixed. Per line it does
// what `pm set-permission-flags --user <userId> <pkg> <perm> <flag>...` and then `pm revoke` do:
// IPermissionManager.updatePermissionFlags(pkg, perm, mask, mask, true, "default:0", userId) (else the 6-argument form
// without the device id), where mask is FLAG_PERMISSION_USER_SET (1) and/or FLAG_PERMISSION_USER_FIXED (2); THEN
// revokeRuntimePermission(pkg, perm, "default:0", userId, null) (else (pkg, perm, userId, null)), whatever the flags
// call did, its throw swallowed (roamd never gated on the revoke's rc either). The answer is the flags call's: `ok <i>`
// when it returned, `no <i> <ExceptionSimpleName>` when it threw. An unknown flags word or a line without three fields
// is `no <i> IllegalArgumentException` and makes no call. `ERR nomethod` (exit 4) when neither form of
// updatePermissionFlags, or neither form of revokeRuntimePermission, exists. The other setup answers are the grant
// mode's. With no mode the helper is the grant mode above, unchanged.
//
// THE BUILD HOST MUST VERIFY, for the declines mode, on the same tree:
//   4. the exact signatures of IPermissionManager.updatePermissionFlags and revokeRuntimePermission in
//      IPermissionManager.aidl: Android 15 and later take (String packageName, String permissionName, int flagMask,
//      int flagValues, boolean checkAdjustPolicyFlagPermission, String persistentDeviceId, int userId) and (String
//      packageName, String permissionName, String persistentDeviceId, int userId, String reason); older trees take the
//      same without the persistentDeviceId.
//   5. that PackageManager.FLAG_PERMISSION_USER_SET is 1 and FLAG_PERMISSION_USER_FIXED is 2.
//   6. that PackageManagerShellCommand's set-permission-flags passes checkAdjustPolicyFlagPermission=true for these
//      user flags, so this helper asks the service for exactly what the forked `pm` call asked.
//
// The binder calls are made by reflection so roam-helpers/run.sh can compile this file against small fakes.
public final class GrantPerms {
    static final String DEVICE_DEFAULT = "default:0"; // VirtualDeviceManager.PERSISTENT_DEVICE_ID_DEFAULT
    static final int FLAG_USER_SET = 1; // PackageManager.FLAG_PERMISSION_USER_SET
    static final int FLAG_USER_FIXED = 2; // PackageManager.FLAG_PERMISSION_USER_FIXED

    public static void main(String[] a) {
        System.exit(run(a, System.in, System.out));
    }

    static int run(String[] a, InputStream in, PrintStream out) {
        try {
            if (a.length != 1 && !(a.length == 2 && "declines".equals(a[1]))) {
                out.println("ERR usage");
                return 2;
            }
            boolean declines = a.length == 2;
            int userId = Integer.parseInt(a[0]);
            Object b = Class.forName("android.os.ServiceManager").getMethod("getService", String.class)
                    .invoke(null, "permissionmgr");
            if (b == null) {
                out.println("ERR noservice");
                return 3;
            }
            Object mgr = Class.forName("android.permission.IPermissionManager$Stub")
                    .getMethod("asInterface", Class.forName("android.os.IBinder")).invoke(null, b);
            Class<?> pm = Class.forName("android.permission.IPermissionManager");
            if (declines) {
                return declines(pm, mgr, userId, in, out);
            }
            Method m4 = find(pm, String.class, String.class, String.class, int.class);
            Method m3 = m4 != null ? null : find(pm, String.class, String.class, int.class);
            if (m4 == null && m3 == null) {
                out.println("ERR nomethod");
                return 4;
            }
            BufferedReader r = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8));
            int i = 0;
            for (String line; (line = r.readLine()) != null;) {
                i++;
                String[] f = line.trim().split("\\s+");
                try {
                    if (f.length != 2) {
                        throw new IllegalArgumentException();
                    }
                    if (m4 != null) {
                        m4.invoke(mgr, f[0], f[1], DEVICE_DEFAULT, userId);
                    } else {
                        m3.invoke(mgr, f[0], f[1], userId);
                    }
                    out.println("ok " + i);
                } catch (Throwable t) {
                    out.println("no " + i + " " + name(t));
                }
            }
            out.flush();
            return 0;
        } catch (Throwable t) {
            out.println("ERR " + name(t));
            return 1;
        }
    }

    // The declines mode (NWP-20261228-14). Both methods are resolved before stdin is read.
    static int declines(Class<?> pm, Object mgr, int userId, InputStream in, PrintStream out) throws Exception {
        Method f7 = method(pm, "updatePermissionFlags", String.class, String.class, int.class, int.class, boolean.class,
                String.class, int.class);
        Method f6 = f7 != null ? null : method(pm, "updatePermissionFlags", String.class, String.class, int.class,
                int.class, boolean.class, int.class);
        Method r5 = method(pm, "revokeRuntimePermission", String.class, String.class, String.class, int.class,
                String.class);
        Method r4 = r5 != null ? null : method(pm, "revokeRuntimePermission", String.class, String.class, int.class,
                String.class);
        if ((f7 == null && f6 == null) || (r5 == null && r4 == null)) {
            out.println("ERR nomethod");
            return 4;
        }
        BufferedReader r = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8));
        int i = 0;
        for (String line; (line = r.readLine()) != null;) {
            i++;
            String[] f = line.trim().split("\\s+");
            int mask = f.length == 3 ? mask(f[2]) : 0;
            if (mask == 0) {
                out.println("no " + i + " IllegalArgumentException");
                continue;
            }
            Throwable failed = null;
            try {
                if (f7 != null) {
                    f7.invoke(mgr, f[0], f[1], mask, mask, true, DEVICE_DEFAULT, userId);
                } else {
                    f6.invoke(mgr, f[0], f[1], mask, mask, true, userId);
                }
            } catch (Throwable t) {
                failed = t;
            }
            try {
                if (r5 != null) {
                    r5.invoke(mgr, f[0], f[1], DEVICE_DEFAULT, userId, null);
                } else {
                    r4.invoke(mgr, f[0], f[1], userId, null);
                }
            } catch (Throwable t) {
                // not gated, as roamd's `pm revoke` rc never was: a fixed permission refuses it
            }
            out.println(failed == null ? "ok " + i : "no " + i + " " + name(failed));
        }
        out.flush();
        return 0;
    }

    // The flags word roamd's declines pass allows, as a FLAG_PERMISSION_* mask; 0 for any other word.
    static int mask(String w) {
        switch (w) {
            case "user-set":
                return FLAG_USER_SET;
            case "user-fixed":
                return FLAG_USER_FIXED;
            case "user-set,user-fixed":
                return FLAG_USER_SET | FLAG_USER_FIXED;
            default:
                return 0;
        }
    }

    static Method find(Class<?> c, Class<?>... types) {
        return method(c, "grantRuntimePermission", types);
    }

    static Method method(Class<?> c, String name, Class<?>... types) {
        try {
            return c.getMethod(name, types);
        } catch (NoSuchMethodException e) {
            return null;
        }
    }

    // The class name only: an exception's message can name the package or the user.
    static String name(Throwable t) {
        Throwable c = t;
        while (c instanceof InvocationTargetException && c.getCause() != null) {
            c = c.getCause();
        }
        String n = c.getClass().getSimpleName();
        return n.isEmpty() ? "Throwable" : n;
    }
}
