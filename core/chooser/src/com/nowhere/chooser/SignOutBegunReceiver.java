package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/**
 * NWP-20261220-16: tells the gate, in USER 0's process, that the running session's own sign-out has begun or has
 * ended with the session still signed in. ProfileActivity runs in the roamed user and sets only its own loggingOff
 * field; the gate's hand-switch watcher (ChooserActivity.handleUserSwitched) cannot see that field. Without this, a
 * switch to user 0 during the sign-out's captures met none of the watcher's refusals, read STATUS ACTIVE and
 * cold-locked a session that was signing out (backlog row "Ending a throwaway session races the gate's hand-switch
 * check, and the phone lands in a cold lock instead of signing out", lynx 2026-11-23).
 *
 * The broadcast has PrefsLiveReceiver's form: explicit, not exported, sent with sendBroadcastAsUser to
 * UserHandle.SYSTEM. It carries the sender's uid and, for the end, one fixed flag. Nothing else: no profile name, no
 * state. The stamp is in memory only, on uptime.
 *
 * runHandSwitch holds the watcher's whole sequence, so the javac cases drive the same code the device runs. The
 * Android calls (STATUS, COLD-LOCK, the current user, the gate's statics) come in through Env.
 */
public final class SignOutBegunReceiver extends BroadcastReceiver {

    static final String EXTRA_UID = "nowhere.signout.uid", EXTRA_ENDED = "nowhere.signout.ended";

    private static final long NONE = Long.MIN_VALUE;
    private static final Object LOCK = new Object();
    private static long sSignOutBegunAt = NONE; // uptime of the stamped sign-out's begin; NONE when there is none
    private static int sSignOutUid = -1;        // the uid that stamped it
    private static boolean sDeferPending = false; // one deferred re-check at a time

    @Override public void onReceive(Context ctx, Intent intent) {
        final int uid = intent.getIntExtra(EXTRA_UID, -1);
        final boolean ended = intent.getBooleanExtra(EXTRA_ENDED, false);
        final boolean took = onSignal(uid, ended, android.os.SystemClock.uptimeMillis());
        android.util.Log.i("NowhereChooser", "sign-out " + (ended ? "ended" : "begun") + " user=" + uid
                + (took ? "" : " ignored") + " (NWP-20261220-16)");
    }

    /** Stamps (begun) or clears (ended) the sign-out. A uid that is not a secondary user is ignored. An end clears only
     *  the stamp of the same uid. A repeated begin of the same uid inside the grace keeps the first stamp, so its
     *  deadline does not move. The uid is not checked against the current user: the race this closes is a switch to
     *  user 0 that lands before this broadcast does. */
    static boolean onSignal(int uid, boolean ended, long now) {
        if (uid <= 0) return false;
        synchronized (LOCK) {
            if (ended) {
                if (sSignOutBegunAt == NONE || uid != sSignOutUid) return false;
                sSignOutBegunAt = NONE;
                sSignOutUid = -1;
                LOCK.notifyAll(); // a deferred re-check runs now, not at the deadline
                return true;
            }
            if (sSignOutBegunAt != NONE && uid == sSignOutUid
                    && now - sSignOutBegunAt < HandSwitchVerdict.SIGN_OUT_GRACE_MS) {
                return true;
            }
            sSignOutBegunAt = now;
            sSignOutUid = uid;
            LOCK.notifyAll();
            return true;
        }
    }

    /** Uptime since the stamped sign-out began, or -1 when none is stamped. */
    static long sinceSignOutBegun(long now) {
        synchronized (LOCK) {
            return sSignOutBegunAt == NONE ? -1L : Math.max(0L, now - sSignOutBegunAt);
        }
    }

    /** Session side: the first act of a sign-out (ProfileActivity.doLogoffImpl, endUnsaved, restartUnsaved). */
    static void sendBegun(Context ctx) { send(ctx, false); }

    /** Session side: a sign-out failed and the session stays signed in, so the watcher judges a later switch as before. */
    static void sendEnded(Context ctx) { send(ctx, true); }

    private static void send(Context ctx, boolean ended) {
        try {
            Intent i = new Intent(ctx, SignOutBegunReceiver.class)
                    .putExtra(EXTRA_UID, android.os.UserHandle.myUserId());
            if (ended) i.putExtra(EXTRA_ENDED, true);
            ctx.sendBroadcastAsUser(i, android.os.UserHandle.SYSTEM);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "sign-out " + (ended ? "ended" : "begun") + " send", t);
        }
    }

    /** The gate's refusal inputs, read fresh by the caller. */
    static final class Guards {
        final long sinceGateSwitchMs;
        final boolean signingOut, coldLockLive, loginInProgress, ownerSession;
        Guards(long sinceGateSwitchMs, boolean signingOut, boolean coldLockLive, boolean loginInProgress,
                boolean ownerSession) {
            this.sinceGateSwitchMs = sinceGateSwitchMs;
            this.signingOut = signingOut;
            this.coldLockLive = coldLockLive;
            this.loginInProgress = loginInProgress;
            this.ownerSession = ownerSession;
        }
    }

    /** What the watcher's sequence needs from Android. ChooserActivity.handleUserSwitched supplies it. */
    interface Env {
        long uptime();
        int currentUser();
        Guards guards();
        /** The daemon's STATUS round trip: true when it reads ACTIVE. */
        boolean statusActive();
        /** The existing COLD-LOCK hand-off (markColdLockIncoming, the wake lock, the daemon's COLD-LOCK). */
        void coldLock();
        /** Logs one fixed verdict word. */
        void log(String word);
        /** Waits on lock for at most ms; the caller holds lock. */
        void await(Object lock, long ms) throws InterruptedException;
    }

    /** The watcher's sequence, on the watcher's own thread. Returns the last verdict word. STATUS is read only when
     *  the verdict without it is COLD_LOCK. On DEFER_SIGNOUT it waits until the sign-out ends or its grace runs out,
     *  then decides once more with no sign-out stamp, if the current user is still 0. A completed sign-out then reads
     *  STATUS not ACTIVE; a failed one, or one still sealing, reaches COLD-LOCK, which the daemon answers "OK LOGOFF"
     *  while that logoff is in flight (core/agent/main.go handleColdLock). */
    static String runHandSwitch(int to, Env env) {
        Guards g = env.guards();
        long since = sinceSignOutBegun(env.uptime());
        String v = HandSwitchVerdict.decide(to, g.sinceGateSwitchMs, g.signingOut, g.coldLockLive, g.loginInProgress,
                g.ownerSession, since, true);
        if (!HandSwitchVerdict.DEFER_SIGNOUT.equals(v)) return finish(to, v, g, since, env);
        env.log(v);
        synchronized (LOCK) {
            if (sDeferPending) return v; // an earlier switch's re-check already waits for this sign-out
            sDeferPending = true;
        }
        try {
            synchronized (LOCK) {
                while (sSignOutBegunAt != NONE) {
                    long left = sSignOutBegunAt + HandSwitchVerdict.SIGN_OUT_GRACE_MS - env.uptime();
                    if (left <= 0) break;
                    try {
                        env.await(LOCK, left);
                    } catch (InterruptedException e) {
                        Thread.currentThread().interrupt();
                        break; // re-check now rather than lose a lock
                    }
                }
            }
        } finally {
            synchronized (LOCK) { sDeferPending = false; }
        }
        if (env.currentUser() != 0) {
            env.log(HandSwitchVerdict.NO_TEARDOWN_TO_USER);
            return HandSwitchVerdict.NO_TEARDOWN_TO_USER;
        }
        g = env.guards();
        v = HandSwitchVerdict.decide(0, g.sinceGateSwitchMs, g.signingOut, g.coldLockLive, g.loginInProgress,
                g.ownerSession, -1L, true);
        return finish(0, v, g, -1L, env);
    }

    private static String finish(int to, String v, Guards g, long since, Env env) {
        if (HandSwitchVerdict.COLD_LOCK.equals(v)) {
            boolean active = env.statusActive();
            v = HandSwitchVerdict.decide(to, g.sinceGateSwitchMs, g.signingOut, g.coldLockLive, g.loginInProgress,
                    g.ownerSession, since, active);
        }
        env.log(v);
        if (HandSwitchVerdict.COLD_LOCK.equals(v)) env.coldLock();
        return v;
    }
}
