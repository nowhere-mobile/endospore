package com.nowhere.chooser;

/**
 * NWP-20270102-18: the hold notice. When a seal's claim record makes this session HOLD an app the user opened here
 * since sign-in, the session gets one notification saying the app is in use on the other device. Before this, a
 * hold that landed while the user was in the app took it away with only logcat to say why: the platform shows
 * {@code AppClaim.hold}'s dialog only when an activity STARTS (backlog §C, "A HOLD LANDS SILENTLY ON AN APP THE USER
 * IS USING").
 *
 * Pure (java.lang and java.util only), so the javac suite core/vendor-common/bin/test-app-claim-java.sh runs it. The
 * Android half (labels, the channel, posting, the file) is CredentialService's "claims" branch.
 *
 * WHO IS TOLD. Only the intersection of the packages this cycle's apply HELD and the apps used in this session
 * ({@code AppHeld.heldNow}, read before the cycle's refresh), so an app the other device opened but this user never
 * touched gets the greyed icon and the tap-time dialog, silently. Once per hold: the noticed set lives in its own file
 * ({@link #FILE}), not in AppClaim's receipt, because writeReceipt rewrites the receipt from scratch and clearReceipt
 * runs before a later hold. {@link #prune} drops a package that is no longer held elsewhere, so a LATER hold of it
 * is announced again. The same file also lists PENDING cancels ({@link #PENDING}): a stale notice whose cancel failed.
 * Pending is not noticed, so a pending line never hides a later hold (RF-007).
 *
 * THE WORDS. The title names the holder by the 2026-09-12 rule (the claim record's third column when present, else
 * {@link HeldElsewhereCopy#WHERE}); the agent already decided the name is unambiguous. The body states the release
 * conditions {@code AppClaim.hold}'s dialog and {@link HeldElsewhereCopy#body} state, so the three surfaces say the
 * same thing. No sentence says what happened to the app here (the foreground behaviour at suspend has not been
 * observed on a device), and no sentence says changes are kept: the 2026-09-10 decision DISCARDS the losing device's
 * changes to opaque app data.
 *
 * NOT HoldNotice: that name is the Auto sweep's Pause/Stop notification helper (NWP-20261203-18), a different hold.
 */
final class AppHoldNotice {
    private AppHoldNotice() {}

    /** The noticed set: one package per line, in the session user's chooser files dir. */
    static final String FILE = "nowhere-appnotice";

    /** The notification channel: its id and the name the user sees in the app's notification settings. */
    static final String CHANNEL = "nowhere_hold";
    static final String CHANNEL_NAME = "Apps in use elsewhere";

    /** One id for every hold notice; the package is the notification TAG, so two packages never collide. */
    static final int NOTIF_ID = 0x0D3D;

    private static final String BODY = "It opens here once that device releases it, signs out or uninstalls it, "
            + "or about an hour after that device is switched off.";

    /**
     * The packages to announce: {@code heldNow} ∩ {@code usedHere} minus {@code noticed}, in heldNow's order, each
     * once. A null argument counts as empty.
     */
    static java.util.List<String> toAnnounce(java.util.List<String> heldNow, java.util.Set<String> usedHere,
                                             java.util.Set<String> noticed) {
        java.util.List<String> out = new java.util.ArrayList<>();
        if (heldNow == null || usedHere == null) return out;
        java.util.Set<String> seen = new java.util.HashSet<>();
        for (String p : heldNow) {
            if (p == null || !usedHere.contains(p)) continue;
            if (noticed != null && noticed.contains(p)) continue;
            if (seen.add(p)) out.add(p);
        }
        return out;
    }

    /**
     * {@code noticed} without the packages no longer held elsewhere, in its order. A package released and later held
     * again is then announced again. A null claimedElsewhere counts as empty and drops everything.
     */
    static java.util.Set<String> prune(java.util.Set<String> noticed, java.util.Set<String> claimedElsewhere) {
        java.util.Set<String> out = new java.util.LinkedHashSet<>();
        if (noticed == null || claimedElsewhere == null) return out;
        for (String p : noticed) if (claimedElsewhere.contains(p)) out.add(p);
        return out;
    }

    /**
     * The prefix of a PENDING line: a notice whose cancel failed and is tried again next cycle (RF-007). A package
     * name never starts with '-'. Pending is NOT noticed: a later hold of that package is announced, and the post
     * replaces the stale notice (same tag, same id), so a pending line never hides a new hold.
     */
    static final char PENDING = '-';

    /**
     * The noticed set from the file's text: one package per line, trimmed. A blank line, a '#' comment, a pending
     * ({@link #PENDING}) line and a line holding '/', '\' or white space are skipped. Null text is an empty set.
     */
    static java.util.Set<String> parse(String text) {
        return lines(text, false);
    }

    /** The pending cancels from the file's text: the {@link #PENDING} lines, without the prefix, checked as parse does. */
    static java.util.Set<String> parsePending(String text) {
        return lines(text, true);
    }

    private static java.util.Set<String> lines(String text, boolean pending) {
        java.util.Set<String> out = new java.util.LinkedHashSet<>();
        if (text == null) return out;
        for (String raw : text.split("\n", -1)) {
            String ln = raw.trim();
            if (ln.isEmpty() || ln.startsWith("#")) continue;
            if ((ln.charAt(0) == PENDING) != pending) continue;
            if (pending) ln = ln.substring(1);
            if (ln.isEmpty() || ln.charAt(0) == PENDING) continue;
            if (ln.indexOf('/') >= 0 || ln.indexOf('\\') >= 0) continue;
            boolean space = false;
            for (int i = 0; i < ln.length() && !space; i++) space = Character.isWhitespace(ln.charAt(i));
            if (space) continue;
            out.add(ln);
        }
        return out;
    }

    /** The file's text for {@code noticed} and no pending cancels. */
    static String render(java.util.Set<String> noticed) {
        return render(noticed, null);
    }

    /**
     * The file's text: a header comment, one package per line of {@code noticed} in the set's order, then one
     * {@link #PENDING} line per package of {@code pending} that is not also noticed.
     */
    static String render(java.util.Set<String> noticed, java.util.Set<String> pending) {
        StringBuilder sb = new StringBuilder("# packages already announced as held elsewhere (NWP-20270102-18)\n");
        if (noticed != null) for (String p : noticed) sb.append(p).append('\n');
        if (pending != null) {
            for (String p : pending) {
                if (noticed == null || !noticed.contains(p)) sb.append(PENDING).append(p).append('\n');
            }
        }
        return sb.toString();
    }

    /** "<label> is in use on <holder>"; a null or empty holder is {@link HeldElsewhereCopy#WHERE}. */
    static String title(String label, String holder) {
        String where = holder == null || holder.isEmpty() ? HeldElsewhereCopy.WHERE : holder;
        return label + " is in use on " + where;
    }

    /** The notice's text: when the app opens here again. */
    static String body() {
        return BODY;
    }
}
