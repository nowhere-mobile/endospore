package com.nowhere.chooser;

/**
 * NWP-20261211-16: times an Unlock or a Create from the tap to ACTION_USER_SWITCHED for the new user, once.
 *
 * <p>The backlog row "An issue report times the sign-in's restore and grant but not the whole sign-in: no
 * Unlock-to-home, no user switch, so a phone's sign-in time cannot be compared end to end". roamLogin arms the clock
 * right before switchToUser, with the tap stamp, the createroamuser-total it measured and the switch stamp (all
 * SystemClock.elapsedRealtime). ensureUserSwitchWatcher's receiver asks {@link #onSwitched} with the user switched TO
 * and the broadcast's own stamp; a match returns the daemon request
 * {@code SIGNIN-HOME\n<uid>\n<home>\n<create>\n<switch>\n<kind>\n} once (core/agent/signin_home.go). A Resume does not
 * arm it.
 *
 * <p>NWP-20270102-17: kind is 0 for an Unlock and 1 for a Create. Both create a user, so the create time cannot tell
 * them apart, and the agent keeps an Unlock's home time as the profile's sign-in history (a Create is not a sign-in).
 *
 * <p>Pure and static: no Android type, so test-signin-home-clock-java.sh runs it under plain javac. Content-free:
 * durations and the uid only.
 */
final class SigninHomeClock {
    /** A switch that completes later than this after switchToUser is not this sign-in's: no record. */
    static final long MAX_SWITCH_MS = 120_000L;

    private static boolean armed;
    private static int armedUid;
    private static long armedTapAt;
    private static long armedCreateMs;
    private static long armedSwitchAt;
    private static boolean armedCreate;

    private SigninHomeClock() {}

    /**
     * Arms the clock for uid, replacing any earlier arm. tapAt and switchAt are elapsedRealtime stamps; isCreate is a
     * Create, not an Unlock.
     */
    static synchronized void arm(int uid, long tapAt, long createMs, long switchAt, boolean isCreate) {
        armed = true;
        armedUid = uid;
        armedTapAt = tapAt;
        armedCreateMs = createMs;
        armedSwitchAt = switchAt;
        armedCreate = isCreate;
    }

    /** Disarms the clock: the switch was refused, so no ACTION_USER_SWITCHED belongs to this sign-in. */
    static synchronized void disarm() {
        armed = false;
    }

    /**
     * The switch to user {@code to} completed at {@code now} (elapsedRealtime). Returns the SIGNIN-HOME request when
     * the clock is armed for {@code to} and the switch completed within MAX_SWITCH_MS of switchToUser, and disarms;
     * null otherwise. A switch to another user leaves the clock armed; a late one disarms it.
     */
    static synchronized String onSwitched(int to, long now) {
        if (!armed || to != armedUid) return null;
        armed = false;
        long sw = now - armedSwitchAt;
        if (sw < 0 || sw > MAX_SWITCH_MS) return null;
        long home = now - armedTapAt;
        return "SIGNIN-HOME\n" + armedUid + "\n" + home + "\n" + armedCreateMs + "\n" + sw + "\n"
                + (armedCreate ? "1" : "0") + "\n";
    }
}
