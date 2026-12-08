package com.nowhere.chooser;

/**
 * NWP-20261224-12: what the gate draws at start and after the daemon's GET-STORE answer, when no owner secret exists.
 *
 * Before this, onCreate drew the enrol screen ("Set a device passphrase") at once whenever no owner secret existed, and
 * on a fresh phone the store answer (configured=no) then replaced it with first run a moment later: the first screen
 * every new phone showed flashed the enrol screen (docs/backlog.md, "First boot flashes "Set a device passphrase" for a
 * moment before the OS agreement"). Now, while first run is not done, the gate draws a plain cover with nothing to tap,
 * and the store answer chooses: configured=no goes to first run, and any other answer (a baked store, or no answer from
 * the daemon) draws the enrol screen. So the gate still never stands without an owner secret (NWP-20260903-10).
 *
 * Pure java.lang: compiled as-is with OsAgreementCases by core/chooser/tests/os-agreement/run.sh.
 */
final class FirstBootScreen {
    private FirstBootScreen() {}

    /** Draw nothing new: the current screen stays. */
    static final int NONE = 0;
    /** Draw the required enrol screen, buildOwnerEnrollScreen(false). */
    static final int ENROL = 1;
    /** Draw the plain cover, buildCoverView(""): the wordmark and a spinner, nothing to tap. */
    static final int COVER = 2;
    /** Start first run: the OS agreement when the ring asks for it, else the welcome. */
    static final int FIRST_RUN = 3;
    /** Show the "no store set" hint. */
    static final int STORE_HINT = 4;

    /** The screen onCreate draws before it asks the daemon GET-STORE. */
    static int atStart(boolean secretSet, boolean firstRunDone, boolean switchingIn) {
        if (secretSet || switchingIn) return NONE;
        return firstRunDone ? ENROL : COVER;
    }

    /**
     * The screen to draw once GET-STORE has answered. configuredNo: the reply holds configured=no. coverUp: atStart drew
     * the cover and nothing has replaced it. A cover with no secret and no configured=no is ENROL: a baked store, or a
     * daemon that did not answer, must not leave the gate without an owner secret.
     */
    static int afterStore(boolean configuredNo, boolean firstRunDone, boolean secretSet, boolean coverUp) {
        if (configuredNo) return firstRunDone ? STORE_HINT : FIRST_RUN;
        return coverUp && !secretSet ? ENROL : NONE;
    }
}
