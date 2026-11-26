package com.nowhere.chooser;

/**
 * NWP-20261128-10: what Back (the button or the swipe) does in ProfileActivity (java.lang only, so it runs under javac).
 *
 * <p>The row "The Profile app closes on Back from any screen ...": Profile swaps its screens in place, and Back used
 * to leave the app from every one of them. Each sub-screen's on-screen Back link already names its real parent, so
 * ProfileActivity records that link's target when it shows the screen, and Back runs it. Once a sign-out has started,
 * Back is swallowed.
 *
 * <p>NWP-20261213-01 (docs/product-decisions.md 2026-11-20, the four tabs): root is the tab whose root screen is shown,
 * null on a sub-screen. Back on the Session root leaves the app; Back on the Apps, Data or Settings root goes to Session
 * (HOME); a sub-screen with no Back link goes to the last tab shown (TAB).
 */
final class ProfileBack {
    private ProfileBack() {}

    enum Act { SWALLOW, TARGET, HOME, TAB, LEAVE }

    static Act decide(boolean loggingOff, ProfileTabs.Tab root, boolean hasTarget) {
        if (loggingOff) return Act.SWALLOW;
        if (root == ProfileTabs.Tab.SESSION) return Act.LEAVE;
        if (root != null) return Act.HOME;
        if (hasTarget) return Act.TARGET;
        return Act.TAB;
    }

    /** Whether the API 33+ OnBackInvokedCallback is registered. On the Session root with no sign-out it is not, so the
     *  platform plays its own back-to-home animation with its peek and leaves the app. */
    static boolean wantCallback(boolean loggingOff, ProfileTabs.Tab root) {
        return loggingOff || root != ProfileTabs.Tab.SESSION;
    }
}
