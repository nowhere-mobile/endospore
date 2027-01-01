package com.nowhere.chooser;

/**
 * NWP-20261216-05 (the backlog row "The gate never checks that the Auto sweep it kicked actually ran, so a sweep
 * service that Android leaves half-restarted swallows every start until a lock"). ChooserActivity.kickAutoMaterialise
 * starts UnarchiveService once, 15 s after the switch lands. On husky 0.5.59 (2026-11-19) the session chooser was
 * killed as the home screen landed, the service was left half-restarted, and that start was swallowed: no app
 * installed until a lock. The gate logged the kick and never looked again.
 *
 * <p>Each sweep pass now sends SWEEP-PASS as its first statement (UnarchiveService.sweepAuto), and the daemon answers
 * GET-SWEEP-PASS with "PASS &lt;whole seconds since the last pass began&gt;" or "NONE". GET-SWEEP alone cannot tell
 * "never ran" from "ran": a pass with nothing to do returns before it takes the AUTO-SWEEP lease. So, {@link #BOUND_MS}
 * after the kick, the gate reads both and decides here. One re-kick at most, then it gives up and says so in the log.
 *
 * <p>PURE: java.lang only. ChooserActivity.SweepKickIo is the device side of {@link Io}.
 */
final class SweepKickCheck {
    private SweepKickCheck() {}

    /** How long after the kick the gate waits before it asks whether a pass began. The kick is sent after the 15 s
     *  wait that follows the landing, so login I/O and the PIN arm are done; a healthy start then runs sweepAuto's
     *  first statement (SWEEP-PASS) within a few seconds, even on a busy device. 60 s leaves that start an order of
     *  magnitude of room before a re-kick, and still re-kicks a swallowed start within about 75 s of the landing,
     *  well before the user waits on the apps for long. */
    static final long BOUND_MS = 60_000L;

    /** Seconds of slack on "the pass began after this kick": the daemon truncates the age to whole seconds, and the
     *  two reads and the kick's own log line take a moment. A pass up to this long before the kick also counts, which
     *  is the accepted limit of a recent-pass check (it is not a per-start id). */
    static final long SLACK_S = 2;

    enum Verdict { WAIT, OK, REKICK, GIVE_UP }

    /** The fixed log line of each completed verdict. No package, no user, no profile. */
    static final String LINE_OK = "#130 sweep kick check: ok";
    static final String LINE_REKICK = "#130 sweep kick check: rekick";
    static final String LINE_GAVE_UP = "#130 sweep kick check: gave-up";

    /** Ages and counts above this are refused as malformed (9 digits: no overflow, and far past any session). */
    private static final int MAX_DIGITS = 9;

    /**
     * The verdict on one check.
     *
     * @param passReply   the daemon's GET-SWEEP-PASS reply: "PASS &lt;n&gt;" or "NONE"
     * @param sweepReply  the daemon's GET-SWEEP reply: "LIVE &lt;n&gt;" or "NONE"
     * @param sinceKickMs how long ago this attempt's start was sent
     * @param attempt     1 for the first kick, 2 after the one re-kick
     * @return WAIT before {@link #BOUND_MS}; OK when a reply is null or malformed (an older daemon, a failed read: never
     *         re-kick on no information), when a pass began after this kick, or when a sweep is live; otherwise REKICK
     *         on attempt 1 and GIVE_UP after it.
     */
    static Verdict decide(String passReply, String sweepReply, long sinceKickMs, int attempt) {
        if (sinceKickMs < BOUND_MS) return Verdict.WAIT;
        long age = parse(passReply, "PASS");
        long live = parse(sweepReply, "LIVE");
        if (age == BAD || live == BAD) return Verdict.OK;
        if (age >= 0 && age <= sinceKickMs / 1000 + SLACK_S) return Verdict.OK;
        if (live >= 0) return Verdict.OK; // a live sweep is never re-kicked
        return attempt <= 1 ? Verdict.REKICK : Verdict.GIVE_UP;
    }

    private static final long BAD = -2;
    private static final long NONE = -1;

    /** NONE for "NONE", the number for "&lt;word&gt; &lt;digits&gt;", BAD for anything else (null included). Surrounding
     *  whitespace from the socket framing is allowed; a sign, a second field or more than MAX_DIGITS digits is not. */
    static long parse(String reply, String word) {
        if (reply == null) return BAD;
        String s = reply.trim();
        if (s.equals("NONE")) return NONE;
        if (!s.startsWith(word + " ")) return BAD;
        String n = s.substring(word.length() + 1);
        if (n.isEmpty() || n.length() > MAX_DIGITS) return BAD;
        long v = 0;
        for (int i = 0; i < n.length(); i++) {
            char c = n.charAt(i);
            if (c < '0' || c > '9') return BAD;
            v = v * 10 + (c - '0');
        }
        return v;
    }

    /** The device side of {@link #run}: the clock, the reads, the free and the one re-kick. */
    interface Io {
        /** A monotonic clock in ms (elapsedRealtime on the device). */
        long now();
        void sleep(long ms) throws InterruptedException;
        /** Whether the kicked user is still the one in front. */
        boolean current();
        /** GET-SWEEP-PASS, bounded; any failure returns "" or null. */
        String passReply();
        /** GET-SWEEP, bounded; any failure returns "" or null. */
        String sweepReply();
        /** NWP-20270107-13: frees a service the system holds restarting with no process, just before the re-kick: the
         *  same start would only wait there. Never stops a service that has a process. Must not throw. */
        default void free() {}
        /** Sends the same start once more. */
        void rekick();
        void log(String line);
    }

    /**
     * Checks a kick sent just now, on the caller's thread (kickAutoMaterialise's own, never the UI thread). Sleeps to
     * the bound, reads both replies, applies {@link #decide}, re-kicks at most once and checks once more. Logs one
     * fixed line per completed verdict.
     *
     * @return the last verdict, or null when it stopped without one: the thread was interrupted, or the kicked user is
     *         no longer in front (a sign-out or a switch; there is nothing left to check)
     */
    static Verdict run(Io io) {
        long kickedAt = io.now();
        int attempt = 1;
        while (true) {
            long waited = io.now() - kickedAt;
            if (waited < BOUND_MS) {
                try { io.sleep(BOUND_MS - waited); } catch (InterruptedException e) { return null; }
                continue;
            }
            if (!io.current()) return null;
            String pass = io.passReply();
            String sweep = io.sweepReply();
            Verdict v = decide(pass, sweep, io.now() - kickedAt, attempt);
            if (v == Verdict.WAIT) continue;
            if (v == Verdict.OK) { io.log(LINE_OK); return v; }
            if (v == Verdict.GIVE_UP) { io.log(LINE_GAVE_UP); return v; }
            if (!io.current()) return null;
            io.log(LINE_REKICK);
            io.free();
            io.rekick();
            kickedAt = io.now();
            attempt++;
        }
    }
}
