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
//
// NWP-20270104-06 (the same row, docs/backlog.md section B "A sign-in starts a process for nearly every step, and on a
// phone where a process start is expensive that roughly doubles the sign-in"): a third mode, `ops`, for the sign-in's
// last per-line forks in grant_perms_for. Before it roamd forked one subshell plus one `cmd appops set ... allow` per
// allowlisted appop: line, one `pm revoke ... INTERNET` per flagged deny: line and, after the grant helper's answer,
// one `cmd appops set ... foreground` per `ok` line with a foreground op. This mode makes those calls in one process.
//
//   CLASSPATH=/system_ext/framework/nowhere-grantperms.jar app_process /system/bin np.GrantPerms <userId> ops < batch
//
// stdin: one tagged line each, three fields split on whitespace:
//   allow <pkg> <op>     what `cmd appops set --user <userId> <pkg> <op> allow` does
//   fg <pkg> <op>        what `cmd appops set --user <userId> <pkg> <op> foreground` does
//   revoke <pkg> <perm>  what `pm revoke --user <userId> <pkg> <perm>` does
// stdout: for line i (1-based) `ok <i>`, or `no <i> <Word>` (an exception's simple class name, unwrapped, or NoUid when
// the package has no uid in that user), then the next line; exit 0 at EOF. Any other first field or field count is
// `no <i> IllegalArgumentException` and makes no call. It never prints a package, an op, a permission or a message.
// Everything is resolved before stdin is read: the binders "appops", "package" and "permissionmgr" (`ERR noservice`,
// exit 3, if any is null), then IAppOpsService.setMode(int, int, String, int), IPackageManager.getPackageUid (the
// (String, long, int) form, else (String, int, int)), revokeRuntimePermission's two forms as the declines mode resolves
// them, and the statics AppOpsManager.strOpToOp and strDebugOpToOp (`ERR nomethod`, exit 4, if setMode, both
// getPackageUid forms, both revoke forms or either static is missing). The other setup answers are the grant mode's.
// Per allow or fg line, as AppOpsService's shell `set` does: the op code is strOpToOp(op) (the `android:` names), else
// strDebugOpToOp(op) (FINE_LOCATION and the other debug names); the uid is getPackageUid(pkg,
// MATCH_UNINSTALLED_PACKAGES, userId), and a negative uid is `no <i> NoUid` with no setMode call; then setMode(code,
// uid, pkg, MODE_ALLOWED or MODE_FOREGROUND). The shell also takes a decimal op number between those two lookups; this
// mode does not, because roamd never writes one. A revoke line calls revokeRuntimePermission(pkg, perm, "default:0",
// userId, null), else (pkg, perm, userId, null), and here its throw IS the answer. A jar older than this mode answers
// `ERR usage`, exit 2, so roamd falls back to the per-line forks with one `GRANT helper fallback (ops)` line.
//
// Run as uid 0 by roamd, as the other modes are.
//
// THE BUILD HOST MUST VERIFY, for the ops mode, on the same tree:
//   7. the exact AIDL signatures of IAppOpsService.setMode (frameworks/base/core/java/com/android/internal/app/
//      IAppOpsService.aidl: (int code, int uid, String packageName, int mode)) and IPackageManager.getPackageUid
//      (frameworks/base/core/java/android/content/pm/IPackageManager.aidl: (String packageName, long flags, int
//      userId) on current trees, (String, int, int) on older ones).
//   8. that AppOpsService.Shell's `set` with a package resolves the op as AppOpsManager.strOpToOp, then
//      strDebugOpToOp, and the uid with getPackageUid(pkg, MATCH_UNINSTALLED_PACKAGES, user), and then calls
//      setMode(op, uid, pkg, mode), so this mode asks the service for exactly what the forked `cmd appops set` asked.
//   9. that AppOpsManager.MODE_ALLOWED is 0, MODE_FOREGROUND is 4 and PackageManager.MATCH_UNINSTALLED_PACKAGES is
//      0x2000.
//  10. that a uid 0 caller passes setMode's MANAGE_APP_OPS_MODES check (enforceManageAppOpsModes) for another user's
//      package, and that endospore.te's appops_service and package_service finds cover the two new lookups.
//
// The binder calls are made by reflection so roam-helpers/run.sh can compile this file against small fakes.
public final class GrantPerms {
    static final String DEVICE_DEFAULT = "default:0"; // VirtualDeviceManager.PERSISTENT_DEVICE_ID_DEFAULT
    static final int FLAG_USER_SET = 1; // PackageManager.FLAG_PERMISSION_USER_SET
    static final int FLAG_USER_FIXED = 2; // PackageManager.FLAG_PERMISSION_USER_FIXED
    static final int MODE_ALLOWED = 0; // AppOpsManager.MODE_ALLOWED
    static final int MODE_FOREGROUND = 4; // AppOpsManager.MODE_FOREGROUND
    static final int MATCH_UNINSTALLED_PACKAGES = 0x2000; // PackageManager.MATCH_UNINSTALLED_PACKAGES

    public static void main(String[] a) {
        System.exit(run(a, System.in, System.out));
    }

    static int run(String[] a, InputStream in, PrintStream out) {
        try {
            if (a.length != 1 && !(a.length == 2 && ("declines".equals(a[1]) || "ops".equals(a[1])))) {
                out.println("ERR usage");
                return 2;
            }
            boolean declines = a.length == 2 && "declines".equals(a[1]);
            boolean ops = a.length == 2 && "ops".equals(a[1]);
            int userId = Integer.parseInt(a[0]);
            Method get = Class.forName("android.os.ServiceManager").getMethod("getService", String.class);
            Object b = get.invoke(null, "permissionmgr");
            Object bao = ops ? get.invoke(null, "appops") : null; // NWP-20270104-06: the ops mode's two binders
            Object bpk = ops ? get.invoke(null, "package") : null;
            if (b == null || (ops && (bao == null || bpk == null))) {
                out.println("ERR noservice");
                return 3;
            }
            Object mgr = Class.forName("android.permission.IPermissionManager$Stub")
                    .getMethod("asInterface", Class.forName("android.os.IBinder")).invoke(null, b);
            Class<?> pm = Class.forName("android.permission.IPermissionManager");
            if (declines) {
                return declines(pm, mgr, userId, in, out);
            }
            if (ops) {
                return ops(pm, mgr, bao, bpk, userId, in, out);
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

    // The ops mode (NWP-20270104-06). Every service and method is resolved before stdin is read.
    static int ops(Class<?> pm, Object mgr, Object bao, Object bpk, int userId, InputStream in, PrintStream out)
            throws Exception {
        Class<?> ib = Class.forName("android.os.IBinder");
        Class<?> ao = Class.forName("com.android.internal.app.IAppOpsService");
        Object aops = Class.forName("com.android.internal.app.IAppOpsService$Stub").getMethod("asInterface", ib)
                .invoke(null, bao);
        Class<?> ip = Class.forName("android.content.pm.IPackageManager");
        Object pkgs = Class.forName("android.content.pm.IPackageManager$Stub").getMethod("asInterface", ib)
                .invoke(null, bpk);
        Class<?> aom = Class.forName("android.app.AppOpsManager");
        Method setMode = method(ao, "setMode", int.class, int.class, String.class, int.class);
        Method uidL = method(ip, "getPackageUid", String.class, long.class, int.class);
        Method uidI = uidL != null ? null : method(ip, "getPackageUid", String.class, int.class, int.class);
        Method rv5 = method(pm, "revokeRuntimePermission", String.class, String.class, String.class, int.class,
                String.class);
        Method rv4 = rv5 != null ? null : method(pm, "revokeRuntimePermission", String.class, String.class, int.class,
                String.class);
        Method strOp = method(aom, "strOpToOp", String.class);
        Method strDebugOp = method(aom, "strDebugOpToOp", String.class);
        if (setMode == null || (uidL == null && uidI == null) || (rv5 == null && rv4 == null) || strOp == null
                || strDebugOp == null) {
            out.println("ERR nomethod");
            return 4;
        }
        BufferedReader r = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8));
        int i = 0;
        for (String line; (line = r.readLine()) != null;) {
            i++;
            String[] f = line.trim().split("\\s+");
            String no = null;
            try {
                if (f.length != 3) {
                    throw new IllegalArgumentException();
                }
                if ("revoke".equals(f[0])) {
                    if (rv5 != null) {
                        rv5.invoke(mgr, f[1], f[2], DEVICE_DEFAULT, userId, null);
                    } else {
                        rv4.invoke(mgr, f[1], f[2], userId, null);
                    }
                } else {
                    int mode;
                    if ("allow".equals(f[0])) {
                        mode = MODE_ALLOWED;
                    } else if ("fg".equals(f[0])) {
                        mode = MODE_FOREGROUND;
                    } else {
                        throw new IllegalArgumentException();
                    }
                    int code = opCode(strOp, strDebugOp, f[2]);
                    int uid;
                    if (uidL != null) {
                        uid = (Integer) uidL.invoke(pkgs, f[1], (long) MATCH_UNINSTALLED_PACKAGES, userId);
                    } else {
                        uid = (Integer) uidI.invoke(pkgs, f[1], MATCH_UNINSTALLED_PACKAGES, userId);
                    }
                    if (uid < 0) {
                        no = "NoUid";
                    } else {
                        setMode.invoke(aops, code, uid, f[1], mode);
                    }
                }
            } catch (Throwable t) {
                no = name(t);
            }
            out.println(no == null ? "ok " + i : "no " + i + " " + no);
        }
        out.flush();
        return 0;
    }

    // An op name as AppOpsService's shell `set` resolves it: the `android:` name, else the debug name.
    static int opCode(Method strOp, Method strDebugOp, String op) {
        try {
            return (Integer) strOp.invoke(null, op);
        } catch (Throwable t) {
            // not an `android:` name
        }
        try {
            return (Integer) strDebugOp.invoke(null, op);
        } catch (Throwable t) {
            throw new IllegalArgumentException();
        }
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
