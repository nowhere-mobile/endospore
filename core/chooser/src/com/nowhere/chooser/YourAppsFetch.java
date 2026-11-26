package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.List;
import java.util.function.Predicate;

/**
 * NWP-20261205-12 (DECIDED UNBUILT 2026-11-06; the backlog row "Tapping an app that is not on the phone in Your apps
 * does not fetch it" is the record): in Your apps, a tap on the icon of a kept app with no code asks first and then
 * fetches it. Chester: "lets follow the same style as play setup", so the question is dn-1023 #5's
 * {@link PlayFetchAskActivity}, with the size and h49 #9's {@link PlayFetchAsk#WHERE}.
 *
 * NWP-20261213-07 (decision: docs/product-decisions.md 2026-11-20, the Profile redesign; the backlog row "An app's icon
 * in Profile › Your apps does nothing when tapped ..." is the record): EVERY Your apps icon acts on a tap, through
 * {@link #tapAction}. An installed app opens; a kept On-demand or Auto app with no code asks and fetches, with or
 * without its placeholder (UnarchiveService fetches from the store either way, NWP-20261207-07); an Off app is offered
 * the keep-mode picker; the rest say why in one line. Which rows fetch is {@link #fetchable}, this screen's own rule:
 * it no longer asks for a placeholder, so it is not nApps' StoreService.mayMaterializeOwn, which stays as it is.
 *
 * Pure: no android.* import, so test-yourapps-fetch-java.sh compiles it with its cases under javac. The tap is
 * ProfileActivity.yourAppsTap.
 *
 * ⚠ {@link #UNKNOWN_APP}, {@link #ICON_DESC}, {@link #CANT_OPEN} and {@link #CANT_FETCH} are DRAFT words, NOT final
 * copy: the PR shows them to Chester.
 */
final class YourAppsFetch {
    private YourAppsFetch() {}

    /** DRAFT. The body for an app with no Play-stack dep when the size could not be read. */
    static final String UNKNOWN_APP = "The download size could not be read. " + PlayFetchAsk.WHERE + " Download now?";

    /** DRAFT. A fetchable row's icon's content description is ICON_DESC + the row's label. */
    static final String ICON_DESC = "Download ";

    /** DRAFT. The tap on an installed app that has no launch intent, or whose launch failed. */
    static final String CANT_OPEN = "This app can't be opened from here.";

    /** DRAFT. The tap on a kept app with no code whose mode does not fetch on a tap (Installed). */
    static final String CANT_FETCH = "This app isn't on the phone and can't be downloaded from here.";

    /** What {@link #tapAction} answers: open the app, ask and fetch it, offer the keep-mode picker, or say why not. */
    static final int TAP_OPEN = 1, TAP_FETCH = 2, TAP_OFFER_KEEP = 3, TAP_CANT_OPEN = 4, TAP_CANT_FETCH = 5;

    /** NWP-20261213-07: what a tap on a Your apps icon does. The code comes first: an installed app opens whatever its
     *  mode, Off included, or says {@link #CANT_OPEN} with no launch intent. With no code, a deferred mode (On-demand
     *  or Auto, the only modes with a sealed copy) fetches -- no placeholder test; an app with no mode (Off) is
     *  offered the keep-mode picker; a kept app in any other mode (Installed) says {@link #CANT_FETCH}.
     *  hasCode: the app's code is on the phone (a placeholder has none). hasLaunch: it has a launch intent. kept: it
     *  has a mode in the keep-set. deferredKept: its mode is On-demand or Auto. */
    static int tapAction(boolean hasCode, boolean hasLaunch, boolean kept, boolean deferredKept) {
        if (hasCode) return hasLaunch ? TAP_OPEN : TAP_CANT_OPEN;
        if (deferredKept) return TAP_FETCH;
        if (!kept) return TAP_OFFER_KEEP;
        return TAP_CANT_FETCH;
    }

    /** NWP-20261213-07: the rows whose tap fetches -- exactly tapAction == TAP_FETCH. No placeholder is needed. */
    static boolean fetchable(boolean hasCode, boolean deferredKept) {
        return !hasCode && deferredKept;
    }

    /** What the tap fetches, and what APP-FETCH-SIZE sizes: the deps with no code, in order, then pkg. A null deps
     *  reads as empty. */
    static List<String> sizeSet(String pkg, List<String> deps, Predicate<String> hasCode) {
        List<String> out = new ArrayList<>();
        if (deps != null) for (String d : deps) if (d != null && !hasCode.test(d)) out.add(d);
        out.add(pkg);
        return out;
    }

    /** The question's body. A known size uses the Play setup's words; bytes <= 0 means the size is unknown, and then
     *  only an app that needs the Play stack says so. */
    static String message(long bytes, boolean playStack) {
        if (bytes > 0) return PlayFetchAsk.message(bytes);
        return playStack ? PlayFetchAsk.UNKNOWN : UNKNOWN_APP;
    }
}
