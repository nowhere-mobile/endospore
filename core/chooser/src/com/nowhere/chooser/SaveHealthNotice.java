package com.nowhere.chooser;

import java.util.List;

/**
 * NWP-20261227-10: the session notice of the health rule {@code save-failing}. The decision of record is
 * docs/product-decisions.md 2026-11-08 ("no LLM in the OS"): a check never repairs on its own, and the user decides.
 * The notice offers "Back up now", the same BACKUP request Profile's button sends. When a check at least
 * {@link HealthNotice#RECHECK_AFTER_FIX_S} seconds after that backup still fires, the body changes and "Details"
 * opens Profile's Data tab. It NEVER offers Sign out: a sign-out while saves fail can lose data. Pure, so
 * core/chooser/test-health-notice-java.sh runs it under javac.
 */
final class SaveHealthNotice {
    private SaveHealthNotice() {}

    static final String RULE_ID = "save-failing";
    static final String TITLE = "Your latest changes aren't saved"; // Chester approved 2026-12-10 (NWP-20261210-31)
    static final String BODY = "The last few saves didn't finish, so your newest changes are only on this phone. Tap Back up now to try again."; // Chester approved 2026-12-10 (NWP-20261210-31)
    static final String BODY_STILL = "Saves are still failing. Keep the phone signed in and connected, and check Profile > Your data for details."; // Chester approved 2026-12-10 (NWP-20261210-31)
    static final String BACKUP = "Back up now"; // DRAFT, Chester approves (NWP-20261227-10)
    static final String DETAILS = "Details"; // DRAFT, Chester approves (NWP-20261227-10)
    /** The action of the Back up now broadcast: HealthFixReceiver sends BACKUP only for this action. */
    static final String ACTION_BACKUP = "com.nowhere.chooser.SAVE_HEALTH_BACKUP";
    /** The notice's id: above DiscardNowReceiver.NOTIF_ID (0x0D3B). */
    static final int NOTIF_ID = 0x0D3C;

    /**
     * What the notice offers, from GET-HEALTH's lines and GET-HEALTH-FIX's reply for this rule. The values are
     * HealthNotice's: NONE, KEEP, FIX_ONLY (BODY and Back up now) and FIX_AND_SIGN_OUT, which here means only the
     * second stage (BODY_STILL, Back up now and Details). It never means Sign out.
     */
    static int offer(List<String> healthLines, String fixReply) {
        return HealthNotice.offerFor(RULE_ID, healthLines, fixReply);
    }
}
