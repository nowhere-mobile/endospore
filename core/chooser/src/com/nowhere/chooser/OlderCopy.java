package com.nowhere.chooser;

/** NWP-20261126-07 (h50 #3 of the 2026-11-01 entry "twenty-two answers to harvests 50, 51 and 52 ...",
 *  docs/product-decisions.md): "The sweep recognises this refusal and does not retry it." A head sealed before
 *  NWP-20261119-02 can carry APK bytes older than the archived placeholder's version (the app was updated from Play
 *  in a session), and PackageInstaller refuses that unarchive (frankel: `version code 26091819 inconsistent with
 *  26102651`). The quiet path of UnarchiveService.materializeLocked reads both versions before the install, and on
 *  an older copy it installs nothing and the sweep does not fetch the app again for the rest of the session. The skip
 *  is per process: UnarchiveService.OLDER_COPY lives in this roamed session's chooser process, in RAM only.
 *  NWP-20261128-20 (h50 #3, slice 2): playCount and endLine, the Auto sweep's end line "1 app needs Play Store to come
 *  back". NWP-20261130-07 (h50 #3, slice 3): rowState and its words, what Your apps shows for a refused app.
 *  NWP-20270107-31: notHere and goneLine, a kept app that is not on this phone at all.
 *  java.* and AppCodeManifest (pure java.*) only, so test-older-copy-java.sh compiles the two alone. */
final class OlderCopy {
    private OlderCopy() {}

    /** True exactly when both versions are known (> 0) and the fetched copy is older than the placeholder. An
     *  unknown version (<= 0: the reader could not read it) is false, so that app installs as before this change:
     *  the check only stops an install that cannot succeed, it never adds a refusal. One guard is enough, because
     *  0 < fetchedVc < placeholderVc implies placeholderVc > 0. */
    static boolean older(long fetchedVc, long placeholderVc) {
        return fetchedVc > 0 && fetchedVc < placeholderVc;
    }

    /** NWP-20261120-44: true when PackageInstaller refused a set because its APKs carry different version codes, its
     *  message "... version code <a> inconsistent with <b>" (frankel 0.5.60, NW-93d10124d97d: 26091819 against
     *  26111619). Any other message, or none, is false, so every other failure ends as it did before. */
    static boolean mixedSet(String installMessage) {
        return installMessage != null
                && java.util.regex.Pattern.compile("version code [0-9]+ inconsistent with [0-9]+").matcher(installMessage).find();
    }

    /** Play Store's package: the installer an app updated from Play records (AppCodeManifest.installer). */
    static final String PLAY = "com.android.vending";

    /** The end line's notification id, beside UnarchiveService.FG_ID (0x0A2D). Its own id, because the sweep's FG_ID
     *  notice is removed when the service stops (STOP_FOREGROUND_REMOVE): an inference, not stated by Chester. */
    static final int NOTICE_ID = 0x0A2E;

    /** NWP-20261128-20: how many of this sweep's older copies Play Store would bring back. 0 unless Play Store is on
     *  the profile (com.android.vending installed or archived for this user: an inference, not stated by Chester).
     *  Only a meta whose installer is Play counts; an unknown installer (null) never counts. */
    static int playCount(String[] metaTexts, boolean playOnProfile) {
        if (!playOnProfile || metaTexts == null) return 0;
        int n = 0;
        for (String t : metaTexts) if (PLAY.equals(AppCodeManifest.installer(t))) n++;
        return n;
    }

    /** NWP-20261128-20: the sweep's end line, null for n <= 0. The words are drafts for Chester to correct (h50 #3). */
    static String endLine(int n) {
        if (n <= 0) return null;
        if (n == 1) return "1 app needs Play Store to come back";
        return n + " apps need Play Store to come back";
    }

    /** NWP-20261130-07: a Your apps row. PLAY has the Play line and the button, NOT_RESTORED the plain line alone. */
    enum RowState { NORMAL, NOT_RESTORED, PLAY }

    /** The words are drafts for Chester to correct (h50 #3). */
    static final String LINE_PLAIN = "Not restored";
    static final String LINE_PLAY = "Not restored · Play Store has a newer version";
    static final String BUTTON = "Open in Play Store";

    /** NWP-20261130-07: refused is OLDER_COPY's answer. An app the user turned Off goes at the sign-out, so its row says
     *  nothing (an inference, not stated by Chester); an app with code again, Play's install, is back to normal. PLAY
     *  needs both of h50 #3's conditions: Play Store on the profile and Play as the app's store (its meta's inst line);
     *  no meta, or an unknown installer, is the plain state. */
    static RowState rowState(boolean refused, boolean kept, boolean installedNow, String metaText, boolean playOnProfile) {
        if (!refused || !kept || installedNow) return RowState.NORMAL;
        return playOnProfile && PLAY.equals(AppCodeManifest.installer(metaText)) ? RowState.PLAY : RowState.NOT_RESTORED;
    }

    /** NWP-20261130-07: the row's line, null for a normal row. */
    static String rowLine(RowState s) {
        if (s == RowState.PLAY) return LINE_PLAY;
        return s == RowState.NOT_RESTORED ? LINE_PLAIN : null;
    }

    /** NWP-20261130-07: only the Play state has the button. */
    static boolean rowButton(RowState s) {
        return s == RowState.PLAY;
    }

    /** NWP-20270107-31: under the app's name in Your apps, for a kept app that is not on this phone. The first words are
     *  h47 #2's (docs/product-decisions.md, 2026-10-28); the rest is a draft for Chester to correct. */
    static final String LINE_GONE = "Not restored · install it again, its data is kept";

    /** NWP-20270107-31: the ONE rule Your apps and the Session page share for "a kept app that is not on this phone": the
     *  packages of modes (package to keep mode), in the map's order, that skip does not name. An On-demand or Auto app
     *  is one only when stored answers and does not name it. When the store has its code and it is still not here, its
     *  data may be what the sign-in could not park (h55 #4, 2026-11-03), and a row would invite the install that wipes
     *  it; or it comes with the app that needs it. stored is asked at most once, and only when such an app is left; null
     *  (not known) leaves it out. */
    static java.util.LinkedHashSet<String> notHere(java.util.Map<String, String> modes,
            java.util.function.Predicate<String> skip, java.util.function.Supplier<java.util.Set<String>> stored) {
        java.util.LinkedHashSet<String> out = new java.util.LinkedHashSet<>();
        java.util.Set<String> have = null;
        boolean asked = false;
        for (java.util.Map.Entry<String, String> e : modes.entrySet()) {
            String pkg = e.getKey(), mode = e.getValue();
            if (skip.test(pkg)) continue;
            if (AppCodeManifest.MODE_ONDEMAND.equals(mode) || AppCodeManifest.MODE_AUTO.equals(mode)) {
                if (!asked) {
                    asked = true;
                    have = stored.get();
                }
                if (have == null || have.contains(pkg)) continue;
            }
            out.add(pkg);
        }
        return out;
    }

    /** NWP-20270107-31: LINE_GONE for a kept app that was not here when the list was built and still is not on the phone,
     *  else null. An app switched Off goes at the sign-out, so its row says nothing, as rowState's. */
    static String goneLine(boolean notHere, boolean kept, boolean onPhoneNow) {
        return notHere && kept && !onPhoneNow ? LINE_GONE : null;
    }

    /** NWP-20261130-07: the app's Play page. */
    static String playPageUri(String pkg) {
        return "market://details?id=" + pkg;
    }
}
