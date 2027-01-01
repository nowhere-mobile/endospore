package com.nowhere.chooser;

import android.content.Context;
import android.content.Intent;

/**
 * NWP-20270107-13 (the backlog row "The gate's check that a kicked Auto sweep began cannot free a sweep service the
 * system left restarting: its one re-kick is the same start, which the system holds"). When the session's chooser dies
 * while UnarchiveService runs, ActivityManager can keep that service on its restart list with no process. Every later
 * start then only waits there (CredSvcWatch's header says why for CredentialService). A stop brings the held record
 * down, and the next start makes a new one.
 *
 * Two callers send a start that must not wait there: the gate's one re-kick (SweepKickCheck, through
 * ChooserActivity.SweepKickIo) and the health notice's Fix (SweepHealthReceiver). Both free the service first.
 *
 * One read is enough here. The gate has waited SweepKickCheck.BOUND_MS and the notice SweepHealth.QUIET_MS, so a normal
 * restart is long over. CredSvcWatch looks 20 s after a sign-in, so it reads twice.
 *
 * The stop also drops the starts that waited. A placeholder tap among them is in TapMemory (UnarchiveReceiver adds it
 * before its start), so the sweep that follows installs it.
 *
 * Not a component: the manifest does not name it.
 */
final class SweepSvc {
    private SweepSvc() {}

    private static final String TAG = "NowhereChooser";

    /** Stops user uid's UnarchiveService when the system holds it restarting with no process, and only then: a service
     *  that has a process may be installing an app. Every matching entry counts (Rule.Seen: one record can be listed
     *  twice). It never throws, so the caller's start always follows. */
    static void freeIfParked(Context ctx, int uid) {
        try {
            final android.app.ActivityManager am = ctx.getSystemService(android.app.ActivityManager.class);
            final String pkg = ctx.getPackageName();
            final android.content.ComponentName cn = new android.content.ComponentName(pkg, pkg + ".UnarchiveService");
            final CredSvcWatch.Rule.Seen seen = new CredSvcWatch.Rule.Seen();
            for (android.app.ActivityManager.RunningServiceInfo info : am.getRunningServices(500)) {
                if (cn.equals(info.service) && android.os.UserHandle.getUserId(info.uid) == uid) {
                    seen.add(info.pid, info.restarting);
                }
            }
            // Nothing but this test sits between the read and the stop.
            if (CredSvcWatch.Rule.stuck(seen.found, seen.pid, seen.restartingAt)) {
                ctx.createContextAsUser(android.os.UserHandle.of(uid), 0).stopService(new Intent(ctx, UnarchiveService.class));
                android.util.Log.i(TAG, "sweep service: restarting with no process, stopped before the next start");
            }
        } catch (Throwable t) {
            android.util.Log.w(TAG, "sweep service: could not be read or stopped, the start is sent anyway");
        }
    }

    /** The health notice's Fix, in the session user's own process: free the service, then the "Install pending apps
     *  now" start, once. It never throws. */
    static void fix(Context ctx) {
        freeIfParked(ctx, android.os.UserHandle.myUserId());
        try {
            ctx.startForegroundService(new Intent(ctx, UnarchiveService.class).setAction(SweepHealth.ACTION_FIX)
                    .putExtra(UnarchiveService.EXTRA_SWEEP, true)
                    .putExtra(UnarchiveService.EXTRA_BY_HAND, true));
        } catch (Throwable t) {
            android.util.Log.w(TAG, "sweep service: the Fix start was refused: " + t.getClass().getName());
        }
    }
}
