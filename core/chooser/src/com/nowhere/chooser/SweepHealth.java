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
 * does). A check at least {@link #RECHECK_AFTER_FIX_MS} after the Fix that still fires adds Sign out, which only opens
 * the Profile screen. A check that is not applicable, or not yet quiet long enough, forgets the quiet start (not
 * applicable only) and the Fix.
 *
 * Sign out comes alone (SIGN_OUT_ONLY) when the pass is stuck: SweepStall abandoned it and its thread has still not
 * left its loop (UnarchiveService.sweepStuck), at a firing check at least {@link #STUCK_MS} after the first firing
 * check that found it so. The Fix would then only join that pass (SweepJoin.enter returns false), and that pass never
 * ends, so the notice stops offering it (NWP-20270104-03, backlog section B row "P1: An Auto sweep stalls after its
 * first fetch ..."; freeing the lane from such a pass is NOWHERE-2430's plan, deferred). A firing check that finds the
 * pass not stuck, and any check that does not fire, forgets the stuck start, so a later stuck pass waits STUCK_MS
 * again.
 *
 * Pure: java.lang only, time is a parameter (elapsedRealtime), and every state access holds the class monitor, so
 * core/chooser/test-media-health-java.sh compiles it with its cases alone. The state is in RAM only. No log line or
 * report value names an app, a label or the profile: numbers and fixed words only.
 */
final class SweepHealth {
    private SweepHealth() {}

    static final long QUIET_MS = 20L * 60 * 1000;
    static final long CHECK_EVERY_MS = 5L * 60 * 1000;
    static final long RECHECK_AFTER_FIX_MS = 5L * 60 * 1000;
    static final long STUCK_MS = 2L * 60 * 1000;

    static final int NOTIF_ID = 0x0A32; // LandingLine.REOPEN_REQUEST holds 0x0A31
    static final int FIX_REQUEST = 0x0A33;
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
            v = NOT_APPLICABLE;
            offer = NONE;
        } else {
            if (applicableSince == UNSET) applicableSince = now;
            quiet = now - quietStart();
            if (quiet < QUIET_MS) {
                fixAt = UNSET;
                stuckSince = UNSET;
                v = CLEAR;
                offer = NONE;
            } else {
                v = FIRING;
                offer = fixAt != UNSET && now - fixAt >= RECHECK_AFTER_FIX_MS ? FIX_AND_SIGN_OUT : FIX_ONLY;
                if (!stuck) stuckSince = UNSET;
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
     *  stuck=<0|1>}; stuck is the last check's stuck input.
     *  quiet_s counts to {@code now} from the quiet start while the last check found the rule applicable, else 0. */
    static synchronized String reportValue(long now) {
        long quietS = verdict == FIRING || verdict == CLEAR ? Math.max(0, now - quietStart()) / 1000 : 0;
        String fix = fixAt == UNSET ? "fix=none" : "fix_age=" + Math.max(0, now - fixAt) / 1000;
        return verdictName(verdict) + " quiet_s=" + quietS + " " + fix + " running=" + bit(lastRunning)
                + " finished=" + bit(finished) + " stuck=" + bit(lastStuck);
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
        finished = lastRunning = lastStuck = false;
        verdict = UNMEASURED;
        lastOffer = NONE;
        pendingLog = null;
    }
}
