package com.nowhere.chooser;

/**
 * NWP-20270103-11: the HOLDER's half of remote release (backlog §C, "REMOTE RELEASE — ask the handset that holds an
 * app to let go of it"; docs/product-decisions.md 2026-09-12, "a handset can let go of its own holds, and can ASK
 * another handset to let go of one"). Pure: it reads text and numbers and returns a verdict. CredentialService's
 * claims cycle does the Android half ({@code honourReleaseAsks}) and lets go through {@code AppHeld.release}, the
 * same call as Profile's Release.
 *
 * THE RULE. The holder decides, by rule and not by dialog. This phone lets go of an app another phone asked for only
 * when the app is idle here AND its data is sealed: it is not in the foreground now (its last foreground event is not a
 * resume), and it has not been used since the last landed save STARTED (its last pause or stop is before that save's
 * announce stamp), and that save was clean. An app with no foreground event in the window was not used in it, and is
 * let go on the same save check. Nothing is shown on this phone.
 *
 * WHY UNSAVED WAITS. The 2026-09-10 discard rule keeps one side of a conflict and throws the other away. If this phone
 * let go of an app whose latest changes are not in the store, the other phone would take the app from older data, and
 * the changes made here would be the side that is discarded. So an app used since the last landed save started waits
 * for the next save. There is NO override: the rule fires on purpose, in exactly the case where it costs the user a
 * session.
 *
 * WHY A PARTIAL SAVE IS NOT CLEAN. GET-SYNC-STATUS answers {@code OK PARTIAL:<scopes>} when a scope such as de or apps
 * was refused, and the daemon still counts that save as landed (noteSealLanded), so GET-SEAL-LANDED moves. The app's
 * data may then not be in the store. Only the exact reply {@code OK} is clean. A persistent PARTIAL, such as #sys
 * before the account is placed, therefore holds every ask until it lapses. That is the safe direction: the asking
 * phone waits, and no data is lost. To narrow the check to the scopes that hold app data is later work.
 *
 * A REQUEST NOT HONOURED HEALS. This phone gives no answer to an ask it does not honour. The agent keeps the ask in
 * nowhere-relreq-in until it lapses on the claim clock (claimTTL, one hour from the ask), so each later claims cycle
 * tries again. This class keeps no clock of its own.
 *
 * THE ASKING PHONE TELLS THE USER. Progress, completion and the lapsed line are the asking phone's half
 * (rel-REMOTEba). This phone logs counts only: never a package, never a unit.
 */
final class ReleaseHonour {
    private ReleaseHonour() {}

    /** The file the seal writes (core/agent/app_claim.go writeReleaseAsksOut): a header, then pkg TAB asking-unit. */
    static final String ASKS_IN = "nowhere-relreq-in";

    /** The usage window the events are read over: AppHeld's USAGE_WINDOW_MS (a case pins that the two are equal). */
    static final long WINDOW_MS = 7L * 24 * 60 * 60 * 1000L;

    // android.app.usage.UsageEvents.Event's activity types (the platform's values, as ConvergeSwap names them).
    static final int ACTIVITY_RESUMED = 1, ACTIVITY_PAUSED = 2, ACTIVITY_STOPPED = 23;

    enum Verdict { HONOUR, IN_USE, UNSAVED }

    /** One foreground event of a package: a resume, or a pause or stop, at a wall-clock time in milliseconds. */
    static final class Event {
        final boolean resumed;
        final long wallMs;

        Event(boolean resumed, long wallMs) {
            this.resumed = resumed;
            this.wallMs = wallMs;
        }
    }

    /** A usage event of one of these types as an {@link Event}; null for every other type (it says nothing here). */
    static Event foreground(int type, long wallMs) {
        if (type == ACTIVITY_RESUMED) return new Event(true, wallMs);
        if (type == ACTIVITY_PAUSED || type == ACTIVITY_STOPPED) return new Event(false, wallMs);
        return null;
    }

    /**
     * The packages of the valid lines of nowhere-relreq-in, each once, in file order. A valid line is
     * {@code pkg<TAB>asking-unit}. Skipped: the header and every other {@code #} line, a line with no tab, an empty
     * package, and a package that looks like a path. The asking unit is not kept. Null text gives no asks.
     */
    static java.util.List<String> parseAsks(String text) {
        java.util.LinkedHashSet<String> out = new java.util.LinkedHashSet<>();
        if (text == null) return new java.util.ArrayList<>(out);
        for (String raw : text.split("\n", -1)) {
            String ln = raw.endsWith("\r") ? raw.substring(0, raw.length() - 1) : raw;
            if (ln.isEmpty() || ln.charAt(0) == '#') continue;
            int tab = ln.indexOf('\t');
            if (tab < 0) continue;
            String pkg = ln.substring(0, tab).trim();
            if (pkg.isEmpty() || pkg.indexOf('/') >= 0 || pkg.indexOf('\\') >= 0 || pkg.equals(".") || pkg.equals(".."))
                continue;
            out.add(pkg);
        }
        return new java.util.ArrayList<>(out);
    }

    /** GET-SEAL-LANDED's reply as seconds: the announce stamp of the last landed save, 0 for none, no answer or junk. */
    static long landedSeconds(String reply) {
        return Math.max(0L, SaveLinesRefresh.parseLanded(reply));
    }

    /** GET-SYNC-STATUS's reply is clean only when it is exactly {@code OK}: not STALE, not OK PARTIAL, not no answer. */
    static boolean clean(String reply) {
        return "OK".equals(reply);
    }

    /**
     * The verdict on one asked package. {@code events} are the package's foreground events in time order; null or empty
     * means none in the window. {@code landedS} is the last landed save's announce stamp in seconds (0 = none).
     */
    static Verdict verdict(String pkg, java.util.List<Event> events, long landedS, boolean clean) {
        Event last = events == null || events.isEmpty() ? null : events.get(events.size() - 1);
        if (last != null && last.resumed) return Verdict.IN_USE;
        if (!clean || landedS <= 0) return Verdict.UNSAVED;
        if (last != null && last.wallMs >= landedS * 1000L) return Verdict.UNSAVED;
        return Verdict.HONOUR;
    }
}
