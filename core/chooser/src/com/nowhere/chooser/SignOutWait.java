package com.nowhere.chooser;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * NWP-20270107-07 (docs/product-decisions.md 2026-12-24, "a time left has to be a range a person can plan by"): what the
 * sign-out screen's poll loop (ProfileActivity.doLogoffImpl) decides from a SEAL-STATUS reply. Pure Java, so
 * core/vendor-common/bin/test-seal-progress-java.sh compiles and runs it off the build host.
 *
 * One instance per sign-out screen. {@link #over} says when missing answers end the wait: one lost poll says nothing
 * about the save, so only {@link #LOST_MS} without any answer does. {@link #line} turns the agent's EST line into the
 * words of the sign-in's time left ({@link RestorePhase#signinEstLine}).
 */
final class SignOutWait {
    /** A run of missing answers this long ends the wait. */
    static final long LOST_MS = 60_000L;

    /** The agent's line: the range's two ends and the time since the sign-out's own work began, in ms. */
    private static final Pattern EST = Pattern.compile("EST ([0-9]{1,18}) ([0-9]{1,18}) ([0-9]{1,18})");

    private boolean losing;   // the last poll had no answer
    private long since;       // when the first missing answer of this run came back

    /** One poll came back at {@code now} (elapsedRealtime), with an answer or without: true when the wait is over. */
    boolean over(boolean answered, long now) {
        if (answered) {
            losing = false;
            return false;
        }
        if (!losing) {
            losing = true;
            since = now;
        }
        return now - since >= LOST_MS;
    }

    /** The time left for the agent's EST line; "" for null, for any other line and for a range that is none. */
    static String line(String est) {
        Matcher m = EST.matcher(est == null ? "" : est);
        if (!m.matches()) return "";
        return RestorePhase.signinEstLine(Long.parseLong(m.group(1)), Long.parseLong(m.group(2)), Long.parseLong(m.group(3)));
    }
}
