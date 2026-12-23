package com.android.internal.app;

// roam-helpers fake variant (NWP-20270104-06): no setMode(int, int, String, int), so np.GrantPerms's ops mode
// answers `ERR nomethod` and exits 4 before it reads stdin. setUidMode keeps the interface a real one.
public interface IAppOpsService {
    void setUidMode(int code, int uid, int mode);

    abstract class Stub {
        public static IAppOpsService asInterface(android.os.IBinder b) {
            return (IAppOpsService) ((android.os.FakeBinder) b).impl;
        }
    }
}
