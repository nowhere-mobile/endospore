package com.android.internal.app;

// roam-helpers fake (NWP-20270104-06): the one method np.GrantPerms's ops mode calls, setMode(code, uid, packageName,
// mode). variants/opsnomode replaces this file with one that has no setMode.
public interface IAppOpsService {
    void setMode(int code, int uid, String packageName, int mode);

    abstract class Stub {
        public static IAppOpsService asInterface(android.os.IBinder b) {
            return (IAppOpsService) ((android.os.FakeBinder) b).impl;
        }
    }
}
