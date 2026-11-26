package com.nowhere.chooser;

/**
 * NWP-20261211-17 (backlog "After the gate's re-check wipes a cold-locked session, the gate keeps offering
 * \"Welcome back\" for it ..."): the gate's rule for withdrawing its resume offer when the user it offers is removed.
 * The gate offers a cold-locked session by uid (enterResumeMode, from GET-COLDLOCK); when the gate itself removes a
 * user (doRemove after a wipe or reap, or consumeNoneRemoval's NONE removal), the offer for that uid names a session
 * that no longer exists, and the gate leaves resume mode for the normal sign-in. Pure: java.lang only.
 */
final class ResumeOfferGone {
    private ResumeOfferGone() {}

    /**
     * True only when the gate is in resume mode, the offered uid is all ASCII digits and parses to removedUid, and
     * removedUid is a secondary user (>= 10). Anything else (null, empty, a sign, a space, an overflow, user 0,
     * another uid) is false.
     */
    static boolean exits(boolean resumeMode, String offeredUid, int removedUid) {
        if (!resumeMode || removedUid < 10 || offeredUid == null || offeredUid.isEmpty()) return false;
        for (int i = 0; i < offeredUid.length(); i++) {
            char c = offeredUid.charAt(i);
            if (c < '0' || c > '9') return false;
        }
        try {
            return Integer.parseInt(offeredUid) == removedUid;
        } catch (NumberFormatException e) {
            return false;
        }
    }
}
