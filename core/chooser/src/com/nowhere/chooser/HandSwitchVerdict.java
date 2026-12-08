package com.nowhere.chooser;

/**
 * NWP-20261220-16: the hand-switch watcher's decision (ChooserActivity.handleUserSwitched, NWP-20260922-06), pure so
 * that its order is pinned by javac cases (core/chooser/test-gate-switch-stamped.sh).
 *
 * The refusals run in the watcher's own order. One refusal is new and sits before the STATUS read: the session's own
 * sign-out began less than SIGN_OUT_GRACE_MS ago (SignOutBegunReceiver). The session's ProfileActivity sets only its
 * own loggingOff field, which the gate process cannot see, so before this slice a switch to user 0 during the
 * sign-out's captures met no refusal and read STATUS ACTIVE (the .roamsession is still there). The watcher then
 * cold-locked a session that was signing out (lynx 2026-11-23).
 *
 * DEFER_SIGNOUT is not a skip: the caller re-runs decide once, with no sign-out stamp, when the sign-out ends or the
 * grace runs out (SignOutBegunReceiver.runHandSwitch). A real lock is never lost.
 */
final class HandSwitchVerdict {
    private HandSwitchVerdict() {}

    /** The gate's own switches are stamped (markGateSwitch); a switch within this window is the gate's. Equal to
     *  ChooserActivity.GATE_SWITCH_GRACE_MS (the suite pins the two). */
    static final long GATE_SWITCH_GRACE_MS = 20_000L;

    /** How long the watcher stands aside after a session's sign-out began. Longer than the END-UNSAVED /
     *  RESTART-UNSAVED budget (the daemon's 75 s socket deadline, the chooser's 90 s read, ProfileActivity.endUnsaved),
     *  shorter than a forgotten failure, and six times GATE_SWITCH_GRACE_MS. */
    static final long SIGN_OUT_GRACE_MS = 120_000L;

    static final String NO_TEARDOWN_TO_USER = "NO_TEARDOWN_TO_USER";
    static final String NO_TEARDOWN_GATE_SWITCH = "NO_TEARDOWN_GATE_SWITCH";
    static final String NO_TEARDOWN_SIGNING_OUT = "NO_TEARDOWN_SIGNING_OUT";
    static final String NO_TEARDOWN_COLD_LOCK = "NO_TEARDOWN_COLD_LOCK";
    static final String NO_TEARDOWN_LOGIN = "NO_TEARDOWN_LOGIN";
    static final String NO_TEARDOWN_OWNER = "NO_TEARDOWN_OWNER";
    static final String DEFER_SIGNOUT = "DEFER_SIGNOUT";
    static final String NO_TEARDOWN_NO_SESSION = "NO_TEARDOWN_NO_SESSION";
    static final String COLD_LOCK = "COLD_LOCK";

    /** @param sinceSignOutBegunMs uptime since the session's SignOutBegun, or negative when no sign-out is stamped.
     *  @param statusActive the daemon's STATUS read ACTIVE. The caller passes true before it reads STATUS, and reads
     *         STATUS only when that answer is COLD_LOCK. */
    static String decide(int to, long sinceGateSwitchMs, boolean signingOut, boolean coldLockLive,
            boolean loginInProgress, boolean ownerSession, long sinceSignOutBegunMs, boolean statusActive) {
        if (to != 0) return NO_TEARDOWN_TO_USER; // a switch TO a user is a login/resume: excluded structurally
        if (sinceGateSwitchMs < GATE_SWITCH_GRACE_MS) return NO_TEARDOWN_GATE_SWITCH;
        if (signingOut) return NO_TEARDOWN_SIGNING_OUT;
        if (coldLockLive) return NO_TEARDOWN_COLD_LOCK;
        if (loginInProgress) return NO_TEARDOWN_LOGIN;
        if (ownerSession) return NO_TEARDOWN_OWNER;
        if (sinceSignOutBegunMs >= 0 && sinceSignOutBegunMs < SIGN_OUT_GRACE_MS) return DEFER_SIGNOUT;
        if (!statusActive) return NO_TEARDOWN_NO_SESSION;
        return COLD_LOCK;
    }
}
