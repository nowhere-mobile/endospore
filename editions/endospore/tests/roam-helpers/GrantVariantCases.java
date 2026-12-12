package np;

import android.os.FakeBinder;
import android.os.ServiceManager;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.lang.reflect.Proxy;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

// NWP-20261227-14: np.GrantPerms against the fake variants of IPermissionManager (variants/), compiled by run.sh
// in their own class dirs. `grant3`: only the pre-Android-15 (String, String, int) form exists, so the helper uses it.
// `grant0`: no form it knows exists, so it answers `ERR nomethod` and exits 4. The fake service is a Proxy, so this one
// source compiles against every variant.
// NWP-20261228-14: the declines mode. `decl6`: only the older updatePermissionFlags (6 arguments) and
// revokeRuntimePermission (4 arguments) exist, so the helper uses them. `decl0` (no updatePermissionFlags form) and
// `declr0` (no revokeRuntimePermission form): `ERR nomethod`, exit 4, no call.
public final class GrantVariantCases {
    public static void main(String[] a) throws Exception {
        final List<String> calls = new ArrayList<>();
        Class<?> pm = Class.forName("android.permission.IPermissionManager");
        Object impl = Proxy.newProxyInstance(pm.getClassLoader(), new Class<?>[] {pm}, (p, m, args) -> {
            StringBuilder b = new StringBuilder(m.getName());
            for (Object o : args == null ? new Object[0] : args) {
                b.append(' ').append(o);
            }
            calls.add(b.toString());
            return null;
        });
        ServiceManager.SERVICES.put("permissionmgr", new FakeBinder(impl));
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        boolean decl = a[0].startsWith("decl");
        int rc = GrantPerms.run(decl ? new String[] {"7", "declines"} : new String[] {"7"},
                new ByteArrayInputStream((decl ? "com.a android.permission.CAMERA user-set,user-fixed\n"
                        : "com.a android.permission.CAMERA\n").getBytes(StandardCharsets.UTF_8)),
                new PrintStream(bo, true, "UTF-8"));
        String out = bo.toString("UTF-8");
        boolean ok;
        String name;
        if ("grant3".equals(a[0])) {
            name = "grant3: only the 3-argument form: it is called with the userId, and the line is ok";
            ok = rc == 0 && out.equals("ok 1\n") && calls.equals(List.of("grantRuntimePermission com.a android.permission.CAMERA 7"));
        } else if ("grant0".equals(a[0])) {
            name = "grant0: no known form: ERR nomethod, exit 4, no call";
            ok = rc == 4 && out.equals("ERR nomethod\n") && calls.isEmpty();
        } else if ("decl6".equals(a[0])) {
            name = "decl6: only the older forms: flags (pkg, perm, 3, 3, true, userId), then revoke (pkg, perm, userId, null); ok";
            ok = rc == 0 && out.equals("ok 1\n") && calls.equals(List.of(
                    "updatePermissionFlags com.a android.permission.CAMERA 3 3 true 7",
                    "revokeRuntimePermission com.a android.permission.CAMERA 7 null"));
        } else if ("decl0".equals(a[0])) {
            name = "decl0: no updatePermissionFlags form: ERR nomethod, exit 4, no call";
            ok = rc == 4 && out.equals("ERR nomethod\n") && calls.isEmpty();
        } else {
            name = "declr0: no revokeRuntimePermission form: ERR nomethod, exit 4, no call";
            ok = rc == 4 && out.equals("ERR nomethod\n") && calls.isEmpty();
        }
        System.out.println((ok ? "ok   " : "FAIL ") + name + (ok ? "" : "\n     got: rc=" + rc + " out=" + out + " calls=" + calls));
        System.exit(ok ? 0 : 1);
    }
}
