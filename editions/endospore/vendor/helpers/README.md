# roamd's app_process helpers (Endospore)

Three small Java programs `nowhere_roamd.sh` runs as uid 0 through `app_process`. Two do what has no shell command:
a binder call into `system_server` on behalf of a roamed user. The third, `np.GrantPerms`, does what `pm grant` does,
for a whole batch in one process. `Android.bp` builds them from source into `/system_ext/framework`; `endospore.mk`
puts all three in `PRODUCT_PACKAGES`. Diaspore ships none, and roamd treats a missing jar as "not carried on this
image" and says so in `roam.log`. For `np.GrantPerms` that is one `GRANT helper fallback: nohelper` line per sign-in,
and the grants then run one `pm grant` per permission, as before. Since `NWP-20261228-14` it is also one `GRANT helper
fallback (internet): nohelper` and one `GRANT helper fallback (declines): nohelper` line, and the INTERNET default and
the declines pass then fork their `pm` calls, as before.

The design -- record formats, pend lines, the gates (apply marker, retry, fingerprint, backoff) and the trade-offs
-- is [`docs/sync-vpn-carry.md`](../../../../docs/sync-vpn-carry.md). The one to know before changing anything: only a
carried 1 is ever pending, and it lands only over a live 0, so a user who turns sync on before the next seal keeps it;
the price is that an app which switches its own sync on at first run beats a carried explicit 0.

| Jar | Class | Used by | What it does |
| --- | --- | --- | --- |
| `nowhere-vpnao.jar` | `np.VpnAlwaysOn` | the `vpnup` op (#159, `NWP-20261010-15`) | `IVpnManager.setAlwaysOnVpnPackage(user, pkg, lockdown)`, or with `defer` the VPN app's consent `setVpnPackageAuthorization(pkg, user, TYPE_VPN_SERVICE)`, which on Endospore sets always-on and arms the block at the tunnel's first connection (`vpn-lockdown-on-first-connect.sh`) |
| `nowhere-grantperms.jar` | `np.GrantPerms` | `grant_perms_for` at sign-in only (no PKGFILTER), `NWP-20261227-14` | reads `<pkg> <perm>` lines on stdin and calls `IPermissionManager.grantRuntimePermission` for each, as user `<uid>` (the Android 15 form with persistent device id `default:0`, else the older 3-argument form). Answers `ok <i>` or `no <i> <exception class>` per line. roamd takes the answer only on exit 0 and one line per input line, in order; anything else (`rc<N>`, a short answer, no jar) is one `GRANT helper fallback` line in `roam.log` and the per-permission `pm grant` loop. The same grant mode takes the sign-in's INTERNET default batch (`<pkg> android.permission.INTERNET`; its fallback line says `(internet)`). With `declines` after `<uid>` (`NWP-20261228-14`) it reads `<pkg> <perm> <user-set\|user-fixed\|user-set,user-fixed>` lines and, per line, calls `updatePermissionFlags(pkg, perm, mask, mask, true, "default:0", uid)` (mask USER_SET 1 and/or USER_FIXED 2; else the form without the device id), then `revokeRuntimePermission(pkg, perm, "default:0", uid, null)` (else the form without the device id) whatever the flags call did. The answer is the flags call's; its fallback line says `(declines)` and forks `pm set-permission-flags` then `pm revoke` per line. With `ops` after `<uid>` (`NWP-20270104-06`) it reads tagged lines, `allow <pkg> <op>`, `fg <pkg> <op>` or `revoke <pkg> <perm>`, and does what `cmd appops set --user <uid> <pkg> <op> allow`, `... foreground` and `pm revoke --user <uid> <pkg> <perm>` do: the op code from `AppOpsManager.strOpToOp`, else `strDebugOpToOp`; the uid from `IPackageManager.getPackageUid(pkg, MATCH_UNINSTALLED_PACKAGES, uid)`; then `IAppOpsService.setMode(code, uid, pkg, MODE_ALLOWED (0) or MODE_FOREGROUND (4))`, or `revokeRuntimePermission(pkg, perm, "default:0", uid, null)` (else the form without the device id). Per line it answers `ok <i>`, `no <i> NoUid` for a package with no uid in that user, or `no <i> <exception class>`; a jar without the mode answers `ERR usage` (exit 2). roamd's fallback line says `GRANT helper fallback (ops)` and forks the `cmd appops` or `pm revoke` call per line |
| `nowhere-syncroam.jar` | `np.SyncRoam` | `sync_apply` after the account restore, `sync_apply_retry` + `sync_seal_capture` at the seal, gated on a fingerprint (`NWP-20261010-15`) | captures and re-applies master auto-sync and every per-account, per-authority sync switch through `IContentService`, enumerating accounts through `IAccountManager`. Started as root, it drops to the system uid (1000) and relaunches itself: as root ContentService silently refuses every per-account switch (`hasAccountAccess` is false for a uid with no package), and the binder driver keeps the credentials of whoever opened `/dev/binder`, which app_process did before `main()`. A switch whose account or adapter package is absent this session comes back as a `pend` line, which the capture lands the first time the framework can take it |

Run by hand on a device (root):

    CLASSPATH=/system_ext/framework/nowhere-vpnao.jar app_process /system/bin np.VpnAlwaysOn <uid> <pkg|""> <0|1|defer>
    CLASSPATH=/system_ext/framework/nowhere-syncroam.jar app_process /system/bin np.SyncRoam capture <uid> < /dev/null
    CLASSPATH=/system_ext/framework/nowhere-syncroam.jar app_process /system/bin np.SyncRoam apply <uid> < <capture>
    CLASSPATH=/system_ext/framework/nowhere-syncroam.jar app_process /system/bin np.SyncRoam retry <uid> < <fix lines | capture>
    CLASSPATH=/system_ext/framework/nowhere-grantperms.jar app_process /system/bin np.GrantPerms <uid> < <pkg perm lines>
    CLASSPATH=/system_ext/framework/nowhere-grantperms.jar app_process /system/bin np.GrantPerms <uid> declines < <pkg perm flags lines>
    CLASSPATH=/system_ext/framework/nowhere-grantperms.jar app_process /system/bin np.GrantPerms <uid> ops < <allow|fg|revoke pkg op-or-perm lines>

⚠ A `SyncRoam capture` prints the user's account NAMES (that is the capture), and so do the `pend` lines after an
`apply`'s answer line. Redirect them to a file; never paste them into a ticket or a log. Everything else the helpers
print is counts, package names, line indices, or `ERR <exception class>`.

On an enforcing build roamd's domain `endospore_priv` needs, for these to run at all: `rx_file_perms` on
`zygote_exec` (`app_process64`'s label) and `find` on `vpn_management_service`, `content_service`, `account_service`
and `permissionmgr_service`, `appops_service` and `package_service` (`np.GrantPerms`; the last two for its ops mode),
plus the ART runtime grants and dontaudits the platform gives its own in-domain app_process users (incidentd,
tradeinmode). All are in `editions/endospore/vendor/sepolicy/endospore.te`. A missing `find` shows as
`ERR: no vpn_management service` or `ERR no-content-service` in `roam.log`, or as `GRANT helper fallback: rc3` (`ERR
noservice`), never as a false success: roamd reads every result back. The tests are
`core/vendor-common/bin/test-roam-helpers-java.sh` (compiled and run against fakes that refuse a root caller per
switch, as the framework does) and `core/vendor-common/bin/test-sync-vpn-roam.sh` (roamd's
half); roamd's half of `np.GrantPerms` is `core/vendor-common/bin/test-grant-window.sh` (G8-G16).
