package com.nowhere.chooser;

/**
 * NWP-20261211-17 (backlog "After the gate's re-check wipes a cold-locked session, the gate keeps offering
 * \"Welcome back\" for it ..."): the gate's rule for withdrawing its resume offer when the user it offers is removed.
 * The gate offers a cold-locked session by uid (enterResumeMode, from GET-COLDLOCK); when the gate itself removes a
 * user (doRemove after a wipe or reap, or consumeNoneRemoval's NONE removal), the offer for that uid names a session
 * that no longer exists, and the gate leaves resume mode for the normal sign-in. Pure: java.lang only.
 *
 * NWP-20270101-14 (backlog "With the login daemon unreachable, the gate drops a cold-locked session's resume screen
 * and shows plain sign-in, with nothing on screen"): reveal() classifies a GET-COLDLOCK reply for the gate's reveal.
 * Only an explicit NONE withdraws the offer; no answer keeps the screen the gate has.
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

    /** reveal(): show the resume screen for the session the reply names. */
    static final int REVEAL_ENTER = 1;
    /** reveal(): the daemon says no session is cold-locked; leave resume mode. */
    static final int REVEAL_EXIT = 2;
    /** reveal(): no usable answer; keep the screen the gate has and ask again. */
    static final int REVEAL_KEEP = 3;

    /**
     * Classifies a GET-COLDLOCK reply. REVEAL_ENTER for a trimmed reply that starts "COLDLOCK " and whose rest holds
     * at least four space-separated fields (uid, keyflag, pinflag, name), the shape applyColdLockReveal parses.
     * REVEAL_EXIT only for exactly "NONE" after a trim. REVEAL_KEEP for everything else: null, "" (a dead socket),
     * an ERR line, a garbled or short COLDLOCK reply.
     */
    static int reveal(String reply) {
        if (reply == null) return REVEAL_KEEP;
        String t = reply.trim();
        if (t.equals("NONE")) return REVEAL_EXIT;
        if (!t.startsWith("COLDLOCK ")) return REVEAL_KEEP;
        String rest = t.substring(9).trim();
        int sp = rest.indexOf(' ');
        int sp2 = sp > 0 ? rest.indexOf(' ', sp + 1) : -1;
        int sp3 = sp2 > 0 ? rest.indexOf(' ', sp2 + 1) : -1;
        return sp3 > 0 && sp2 > sp + 1 && sp3 > sp2 + 1 && sp3 + 1 < rest.length() ? REVEAL_ENTER : REVEAL_KEEP;
    }
}
