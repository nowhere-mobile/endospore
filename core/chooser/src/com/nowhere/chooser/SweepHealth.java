package com.nowhere.chooser;

/**
 * NWP-20261227-08: the health rule `sweep-stalled`. Backlog row "The phone does not notice when the Auto sweep stops
 * installing apps" (§B); it diagnoses the row "P1: An Auto sweep stalls after its first fetch and no app installs for
 * the rest of the session ...". Decision of record: docs/product-decisions.md, 2026-11-08 (a fixed rule: a condition,
 * a fix and a message; it runs during a session, nothing leaves the phone, it never repairs on its own and never signs
 * out on its own).
 *
 * The condition: the session has Auto apps pending, the network rule lets the Auto sweep download (AutoSweepNet), no
 * Pause or Stop holds it (SweepHold), and the sweep has advanced nothing for {@link #QUIET_MS}. An advance is a step
 * entered or moved (UnarchiveService.step, stepProgress), an app's outcome (AUTO-SWEEP-APP) or a pass start. The
 * quiet time counts from the later of the last advance and the first check that found the rule applicable, so a
 * restarted chooser process waits a full QUIET_MS, never less.
 *
 * Bounded reading: a sweep whose last pass in this process worked through its list (not abandoned, SweepStall) and
 * that no start has asked again is FINISHED, not stalled. Its failed apps are SweepFailNotice's notice and Try again,
 * and this rule is not applicable then, or it would post again every 20 minutes for an app that fails on each try.
 *
 * The Fix is the "Install pending apps now" start (a by-hand sweep, which joins a running stuck pass as that row's tap
 * does). The receiver sends it at the tap, after it frees a sweep service the system holds restarting with no process
 * (NWP-20270107-13, SweepSvc.fix). A check at least {@link #RECHECK_AFTER_FIX_MS} after the Fix that still fires adds
 * Sign out, which only opens the Profile screen. A check that is not applicable, or not yet quiet long enough, forgets
 * the quiet start (not applicable only) and the Fix.
 *
 * Sign out comes alone (SIGN_OUT_ONLY) when the pass is stuck: SweepStall abandoned it and its thread has still not
 * left its loop (UnarchiveService.sweepStuck), at a firing check at least {@link #STUCK_MS} after the first firing
 * check that found it so. The Fix would then only join that pass (SweepJoin.enter returns false), and that pass never
 * ends, so the notice stops offering it (NWP-20270104-03, backlog section B row "P1: An Auto sweep stalls after its
 * first fetch ..."). A firing check that finds the pass not stuck, and any check that does not fire, forgets the stuck
 * start, so a later stuck pass waits STUCK_MS again.
 *
 * The restart (NWP-20270105-02): docs/product-decisions.md, "2026-12-21 -- DECIDED: a sweep pass that never unwinds is
 * freed by restarting the session's chooser process, not by an in-process release". The restart is this rule's one
 * automatic act, with the one sweep start it arms. It is due exactly where the offer becomes SIGN_OUT_ONLY ({@link
 * #STUCK_MS}): {@link #claimRestart} is true once per stuck episode, the receiver asks the daemon (AUTO-SWEEP-RESTART,
 * at most 2 per session: the daemon's RAM count survives the process) and, when granted, ends its own process, which
 * comes back with the lane, the walk and the join free. Before it ends the process the receiver waits at most {@link
 * #WORK_WAIT_MS} for the session's credential service to end its running work ({@link #waitForWork}, NWP-20270107-19),
 * then stops that service and the sweep service (NWP-20261224-23), so the system holds no record of either that would
 * keep a later start from the new process. A sign-out begun by the end of that wait calls the restart off: nothing is
 * armed, stopped or ended, and the episode's restart is spent. The next Auto sweep of that new process (NWP-20270106-01;
 * docs/product-decisions.md, "2026-12-22 -- DECIDED: after a granted restart the fresh chooser starts the next Auto
 * sweep itself, once"): a granted restart arms one start, {@link #RESTART_START_DELAY_MS} after the wait's end, with
 * no retry, so at most two per session. Nothing else arms or starts anything: a refused or unanswered claim keeps Sign out alone, and
 * an ordinary process birth starts no sweep. The rule never signs out.
 *
 * Pure: java.lang and java.util.function only, time is a parameter (elapsedRealtime), and every state access holds the
 * class monitor (waitForWork has no state and must not hold it), so core/chooser/test-media-health-java.sh compiles it
 * with its cases alone. The state is in RAM only. No log line or report value names an app, a label or the profile:
 * numbers and fixed words only.
 */
final class SweepHealth {
    private SweepHealth() {}

    static final long QUIET_MS = 20L * 60 * 1000;
    static final long CHECK_EVERY_MS = 5L * 60 * 1000;
    static final long RECHECK_AFTER_FIX_MS = 5L * 60 * 1000;
    static final long STUCK_MS = 2L * 60 * 1000;

    static final int NOTIF_ID = 0x0A32; // LandingLine.REOPEN_REQUEST holds 0x0A31
    static final int FIX_REQUEST = 0x0A33;
    /** NWP-20270106-01: the one sweep start a granted restart arms: its request code, and its delay from the end
     *  of the wait for running work. */
    static final int RESTART_START_REQUEST = 0x0A34;
    static final long RESTART_START_DELAY_MS = 5000L;
    /** NWP-20270107-19: how long a granted restart waits for the credential service's running work, and the time between
     *  two looks. Proposed values, not decided ones: longer than a settled text delivery (20 + 15 + 45 s, TelIngest),
     *  shorter than CHECK_EVERY_MS. */
    static final long WORK_WAIT_MS = 2L * 60 * 1000;
    static final long WORK_POLL_MS = 500L;
    static final String ACTION_FIX = "com.nowhere.chooser.SWEEP_HEALTH_FIX";

    static final String TITLE = "Apps aren't installing"; // Chester approved 2026-12-10 (NWP-20261210-31)
    static final String BODY = "Some of your apps are waiting to install, but nothing has arrived for a while. Tap Fix to try again."; // Chester approved 2026-12-10 (NWP-20261210-31)
    static final String BODY_STILL = "Still stuck. Signing out and back in usually fixes it."; // Chester approved 2026-12-10 (NWP-20261210-31)
    static final String FIX = "Fix"; // DRAFT, Chester approves (NWP-20261227-08)

    // What a check offers.
    static final int NONE = 0;             // no notice: cancel it
    static final int FIX_ONLY = 2;
    static final int FIX_AND_SIGN_OUT = 3;
    static final int SIGN_OUT_ONLY = 4;    // the pass is stuck: a Fix would only join it

    // The last check's verdict.
    static final int UNMEASURED = 0, FIRING = 1, CLEAR = 2, NOT_APPLICABLE = 3;

    /** No time recorded. Not 0: elapsedRealtime can be 0 in the cases. */
    private static final long UNSET = Long.MIN_VALUE;

    private static long lastAdvance = UNSET;
    private static long applicableSince = UNSET;
    private static long fixAt = UNSET;
    private static long stuckSince = UNSET;
    private static boolean finished;
    private static int verdict = UNMEASURED;
    private static boolean lastRunning;
    private static boolean lastStuck;
    private static int lastOffer = NONE;
    private static String pendingLog;
    /** NWP-20270105-02: this stuck episode already claimed its restart. Cleared wherever stuckSince is. */
    private static boolean restartAsked;
    /** NWP-20270105-02: the daemon's restart count for this session, as last read (0 until read). */
    private static int restarts;

    /** The sweep advanced: a step entered or moved, or an app's outcome. */
    static synchronized void advance(long now) {
        lastAdvance = now;
    }

    /** A sweep pass starts: an advance, and the sweep is no longer finished. */
    static synchronized void passBegan(long now) {
        lastAdvance = now;
        finished = false;
    }

    /** The sweep's last pass ended and no start joined it: finished unless it was abandoned (SweepStall). */
    static synchronized void passEnded(boolean abandoned, long now) {
        finished = !abandoned;
    }

    /** The user tapped Fix. */
    static synchronized void noteFix(long now) {
        fixAt = now;
    }

    /** One check: what the notice offers now. {@code pending}: Auto apps wait to install; {@code mayFetch}: the network
     *  rule lets the Auto sweep download; {@code held}: a Pause or Stop holds it; {@code running}: a sweep owns the
     *  walk (SweepJoin). The pass is never stuck here. */
    static int check(boolean pending, boolean mayFetch, boolean held, boolean running, long now) {
        return check(pending, mayFetch, held, running, false, now);
    }

    /** One check, as above; {@code stuck}: the abandoned pass's thread has not left its loop
     *  (UnarchiveService.sweepStuck). */
    static synchronized int check(boolean pending, boolean mayFetch, boolean held, boolean running, boolean stuck,
                                  long now) {
        lastRunning = running;
        lastStuck = stuck;
        boolean applicable = pending && mayFetch && !held && !(!running && finished);
        int v;
        int offer;
        long quiet = 0;
        if (!applicable) {
            applicableSince = UNSET;
            fixAt = UNSET;
            stuckSince = UNSET;
            restartAsked = false;
            v = NOT_APPLICABLE;
            offer = NONE;
        } else {
            if (applicableSince == UNSET) applicableSince = now;
            quiet = now - quietStart();
            if (quiet < QUIET_MS) {
                fixAt = UNSET;
                stuckSince = UNSET;
                restartAsked = false;
                v = CLEAR;
                offer = NONE;
            } else {
                v = FIRING;
                offer = fixAt != UNSET && now - fixAt >= RECHECK_AFTER_FIX_MS ? FIX_AND_SIGN_OUT : FIX_ONLY;
                if (!stuck) { stuckSince = UNSET; restartAsked = false; }
                else if (stuckSince == UNSET) stuckSince = now;
                else if (now - stuckSince >= STUCK_MS) offer = SIGN_OUT_ONLY;
            }
        }
        if (v != verdict || (offer == SIGN_OUT_ONLY) != (lastOffer == SIGN_OUT_ONLY)) {
            pendingLog = logLine(v, Math.max(0, quiet) / 1000, pending, mayFetch, held, running, finished, stuck);
        }
        verdict = v;
        lastOffer = offer;
        return offer;
    }

    /** NWP-20270105-02: true once per stuck episode, at an offer of SIGN_OUT_ONLY: the receiver then asks the daemon
     *  for the restart. False for every other offer and for a later check of the same episode. */
    static synchronized boolean claimRestart(int offer) {
        if (offer != SIGN_OUT_ONLY || restartAsked) return false;
        restartAsked = true;
        return true;
    }

    /** NWP-20270107-19: waits until {@code inFlight} reads 0, at most {@link #WORK_WAIT_MS} by {@code now}
     *  (elapsedRealtime, so a phone that slept is past the bound when it wakes), one {@code sleep} of {@link
     *  #WORK_POLL_MS} between two reads and none when the first read is 0. Returns the last count read: 0 when the work
     *  ended. A throw ends the wait and returns the last count, -1 when there is none.
     *  Not synchronized, unlike its neighbours: it touches no state of this class, and two minutes inside the class
     *  monitor would hold up the sweep's advance() and, at a start, noteFix() on the main thread. */
    static int waitForWork(java.util.function.IntSupplier inFlight, java.util.function.LongSupplier now,
                           java.util.function.LongConsumer sleep) {
        int left = -1;
        try {
            left = inFlight.getAsInt();
            if (left <= 0) return left;
            long from = now.getAsLong();
            while (left > 0 && now.getAsLong() - from < WORK_WAIT_MS) {
                sleep.accept(WORK_POLL_MS);
                left = inFlight.getAsInt();
            }
        } catch (Throwable t) {
            // The restart follows with the last count: the caller logs it.
        }
        return left;
    }

    /** NWP-20270105-02: the AUTO-SWEEP-RESTART reply: n for exactly "OK <n>" with 1 <= n <= 9, else -1 (no reply,
     *  LIMIT, BLANK, ERR or anything else). */
    static int restartGranted(String reply) {
        int n = oneDigit(reply, "OK ");
        return n >= 1 ? n : -1;
    }

    /** NWP-20270105-02: the GET-SWEEP-RESTARTS reply: n for exactly "RESTARTS <n>" with 0 <= n <= 9, else -1. */
    static int restartsRead(String reply) {
        return oneDigit(reply, "RESTARTS ");
    }

    /** The digit after {@code head} when the reply is exactly that head and one digit, else -1. */
    private static int oneDigit(String reply, String head) {
        if (reply == null || reply.length() != head.length() + 1 || !reply.startsWith(head)) return -1;
        char c = reply.charAt(head.length());
        return c >= '0' && c <= '9' ? c - '0' : -1;
    }

    /** NWP-20270105-02: the daemon's restart count; a negative n (no valid reply) keeps the last count. */
    static synchronized void noteRestarts(int n) {
        if (n >= 0) restarts = n;
    }

    /** Under the monitor: the later of the last advance and the first applicable check. */
    private static long quietStart() {
        return lastAdvance == UNSET ? applicableSince : Math.max(lastAdvance, applicableSince);
    }

    /** The log line of the last verdict change, once, or null. */
    static synchronized String takeLog() {
        String l = pendingLog;
        pendingLog = null;
        return l;
    }

    /** The one log line per verdict change, and per change of the offer to or from SIGN_OUT_ONLY. Numbers and fixed
     *  words only: no app, label or profile can enter it. */
    static String logLine(int v, long quietS, boolean pending, boolean mayFetch, boolean held, boolean running,
                          boolean finished, boolean stuck) {
        return "sweep health: " + verdictName(v) + " (quiet_s=" + quietS + " pending=" + bit(pending)
                + " net=" + bit(mayFetch) + " held=" + bit(held) + " running=" + bit(running)
                + " finished=" + bit(finished) + " stuck=" + bit(stuck) + ")";
    }

    /** The issue report's sweep_health value, from the last check:
     *  {@code <FIRING|CLEAR|NOT-APPLICABLE|UNMEASURED> quiet_s=<n> <fix_age=<n>|fix=none> running=<0|1> finished=<0|1>
     *  stuck=<0|1> restarts=<n>}; stuck is the last check's stuck input, restarts the daemon's restart count for this
     *  session as last read (0 until read, NWP-20270105-02).
     *  quiet_s counts to {@code now} from the quiet start while the last check found the rule applicable, else 0. */
    static synchronized String reportValue(long now) {
        long quietS = verdict == FIRING || verdict == CLEAR ? Math.max(0, now - quietStart()) / 1000 : 0;
        String fix = fixAt == UNSET ? "fix=none" : "fix_age=" + Math.max(0, now - fixAt) / 1000;
        return verdictName(verdict) + " quiet_s=" + quietS + " " + fix + " running=" + bit(lastRunning)
                + " finished=" + bit(finished) + " stuck=" + bit(lastStuck) + " restarts=" + restarts;
    }

    static String verdictName(int v) {
        if (v == FIRING) return "FIRING";
        if (v == CLEAR) return "CLEAR";
        if (v == NOT_APPLICABLE) return "NOT-APPLICABLE";
        return "UNMEASURED";
    }

    private static String bit(boolean b) {
        return b ? "1" : "0";
    }

    /** For the cases only: a fresh process. */
    static synchronized void reset() {
        lastAdvance = applicableSince = fixAt = stuckSince = UNSET;
        finished = lastRunning = lastStuck = restartAsked = false;
        restarts = 0;
        verdict = UNMEASURED;
        lastOffer = NONE;
        pendingLog = null;
    }
}
