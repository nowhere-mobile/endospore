package com.nowhere.relay.ring;

import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;

import com.nowhere.relay.push.OutcomeWord;

import java.util.Iterator;
import java.util.LinkedHashSet;

/**
 * Phone B's {@link RelayConnectionService.RingSignal} through the session chooser (docs/call-relay.md 5.1, 5.4, 6.3;
 * R5b; NWP-20261227-17). The chooser of the session that opened the ring talks to the login daemon; this app only
 * hands it explicit broadcasts (PushReceiver builds them):
 * <pre>
 *   ACCEPT  -> "sent" | "none"             the daemon sent this phone's accept to phone A, or did not
 *   OUTCOME -> a class, "-" or "unknown"   phone A's answer for role b, read by {@link OutcomeWord}
 *   HANGUP  -> "ok" | "none"               this phone hung up an active call (5.4)
 * </pre>
 * {@link #sendAccept}: ACCEPT; on "sent" OUTCOME every {@link #POLL_MS} until a word other than WAIT, for at most
 * {@link #ANSWER_MS} from the accept. WON calls won and then OUTCOME every {@link #ACTIVE_POLL_MS} while the call is
 * ACTIVE, until ENDED calls ended. TAKEN calls taken; CANCEL, ENDED before the win, "none", no answer and the bound
 * call cancel. {@link #sendEnd}: HANGUP once per call, and the poll stops. Every step runs on the main thread (the
 * {@link Scheduler}); one poll chain at a time (one call at a time, RingRace 8.4), and none after the call ends.
 * Every hand-off has a bound: a reply that never comes reads as no answer. Without a media door a won call is active
 * with no media and Hang up still ends it (RelayConnectionService's no-door path).
 *
 * No log line here holds a call id, a number or a label: fixed text and step names only. Nothing is written to disk.
 */
public final class ChooserSignal implements RelayConnectionService.RingSignal {

    /** The three chooser actions; PushReceiver maps each to its action string. */
    public enum Verb { ACCEPT, OUTCOME, HANGUP }

    /** The chooser's result data; null when nobody answered. */
    public interface Reply { void on(String data); }

    /** Hands {@code verb} for {@code callId} to the session chooser; {@code reply} gets its result, at most once. */
    public interface Handoff { void send(Verb verb, String callId, Reply reply); }

    /** The main thread and its monotonic clock (the main Handler on the device; a fake in tests). */
    public interface Scheduler {
        long now();
        void post(Runnable r);
        void postDelayed(Runnable r, long delayMs);
        void remove(Runnable r);
    }

    /** The ring race's doors: RelayConnectionService on the device, a fake in tests. */
    public interface Doors {
        RingRace.State stateOf(String callId);
        void won(String callId);
        void taken(String callId);
        void cancel(String callId);
        void ended(String callId);
    }

    /** The wait between two OUTCOME asks while phone A decides. */
    static final long POLL_MS = 500L;
    /** The wait between two OUTCOME asks while the call is active. */
    static final long ACTIVE_POLL_MS = 1_000L;
    /** How long after the accept phone A has to decide; then this phone stops ringing. */
    static final long ANSWER_MS = 30_000L;
    /** The bound on one hand-off's reply while phone A decides (never past {@link #ANSWER_MS}). */
    static final long REPLY_MS = 5_000L;
    /** The bound on one hand-off's reply while the call is active. */
    static final long ACTIVE_REPLY_MS = 1_000L;
    /** How many hung-up call ids are remembered, so a second Hang up sends nothing. */
    static final int HUNG_UP_MAX = 64;

    private final Handoff handoff;
    private final Scheduler sched;
    private final Doors doors;

    /** One call's poll chain. Main thread only. */
    private static final class Chain {
        final String callId;
        final long deadline;
        boolean active;       // after WON: OUTCOME asks while ACTIVE
        Runnable pending;     // the next poll, or the outstanding hand-off's bound

        Chain(String callId, long deadline) { this.callId = callId; this.deadline = deadline; }
    }

    private Chain chain;                                              // main thread only; null when none
    private final LinkedHashSet<String> hungUp = new LinkedHashSet<>();  // main thread only

    public ChooserSignal(Handoff handoff, Scheduler sched, Doors doors) {
        if (handoff == null || sched == null || doors == null) throw new IllegalArgumentException("null door");
        this.handoff = handoff;
        this.sched = sched;
        this.doors = doors;
    }

    // ===== RingSignal =====

    @Override
    public void sendAccept(String callId) {
        if (callId == null || doors.stateOf(callId) != RingRace.State.ACCEPT_SENT) return;
        Chain old = chain;
        if (old != null && old.callId.equals(callId)) return;
        if (old != null) stop(old);
        Chain c = new Chain(callId, sched.now() + ANSWER_MS);
        chain = c;
        ask(c, Verb.ACCEPT, REPLY_MS, data -> accepted(c, data));
    }

    @Override
    public void sendEnd(String callId) {
        if (callId == null) return;
        Chain c = chain;
        if (c != null && c.callId.equals(callId)) stop(c);
        if (!hungUp.add(callId)) return;
        Iterator<String> it = hungUp.iterator();
        while (hungUp.size() > HUNG_UP_MAX && it.hasNext()) { it.next(); it.remove(); }
        try {
            handoff.send(Verb.HANGUP, callId, data -> Log.i(RelayConnectionService.TAG, "hang-up handed: "
                    + ("ok".equals(data) ? "ok" : "none".equals(data) ? "none" : "no answer")));
        } catch (RuntimeException e) {
            Log.w(RelayConnectionService.TAG, "hang-up not handed: " + e.getClass().getSimpleName());
        }
    }

    // ===== the chain (main thread) =====

    /** ACCEPT's reply: "sent" starts the OUTCOME poll; anything else ends the ring here. */
    private void accepted(Chain c, String data) {
        if (!polling(c)) { stop(c); return; }
        if (!"sent".equals(data)) {
            stop(c);
            Log.i(RelayConnectionService.TAG, "accept not taken");
            doors.cancel(c.callId);
            return;
        }
        next(c, POLL_MS);
    }

    /** One OUTCOME ask, if the chain is still this call's and the call is still in the phase it polls. */
    private void poll(Chain c) {
        if (!polling(c)) { stop(c); return; }
        if (c.active) {
            ask(c, Verb.OUTCOME, ACTIVE_REPLY_MS, data -> activeOutcome(c, data));
            return;
        }
        long left = c.deadline - sched.now();
        if (left <= 0) {
            stop(c);
            Log.i(RelayConnectionService.TAG, "no answer from phone A in time");
            doors.cancel(c.callId);
            return;
        }
        ask(c, Verb.OUTCOME, Math.min(REPLY_MS, left), data -> outcome(c, data));
    }

    /** OUTCOME's reply while phone A decides. */
    private void outcome(Chain c, String data) {
        if (!polling(c)) { stop(c); return; }
        OutcomeWord.Step step = OutcomeWord.step(data);
        switch (step) {
            case WON:
                c.active = true;
                Log.i(RelayConnectionService.TAG, "outcome " + step);
                doors.won(c.callId);
                next(c, ACTIVE_POLL_MS);
                return;
            case TAKEN:
                stop(c);
                Log.i(RelayConnectionService.TAG, "outcome " + step);
                doors.taken(c.callId);
                return;
            case CANCEL:
            case ENDED:
                stop(c);
                Log.i(RelayConnectionService.TAG, "outcome " + step);
                doors.cancel(c.callId);
                return;
            default:
                next(c, Math.max(0L, Math.min(POLL_MS, c.deadline - sched.now())));
        }
    }

    /** OUTCOME's reply while the call is active: only ENDED acts. */
    private void activeOutcome(Chain c, String data) {
        if (!polling(c)) { stop(c); return; }
        if (OutcomeWord.step(data) == OutcomeWord.Step.ENDED) {
            stop(c);
            Log.i(RelayConnectionService.TAG, "outcome ENDED while active");
            doors.ended(c.callId);
            return;
        }
        next(c, ACTIVE_POLL_MS);
    }

    /** True while {@code c} is the chain and its call is in the state its phase polls (ACCEPT_SENT, then ACTIVE). */
    private boolean polling(Chain c) {
        if (chain != c) return false;
        RingRace.State want = c.active ? RingRace.State.ACTIVE : RingRace.State.ACCEPT_SENT;
        return doors.stateOf(c.callId) == want;
    }

    /** Schedules the chain's next poll. */
    private void next(Chain c, long delayMs) {
        Runnable p = () -> { if (chain == c) poll(c); };
        c.pending = p;
        sched.postDelayed(p, delayMs);
    }

    /**
     * Hands {@code verb} with a bound of {@code boundMs}: {@code then} runs once, on the main thread, with the reply,
     * or with null when the bound passes first or the hand-off throws. Nothing runs once the chain has stopped.
     */
    private void ask(Chain c, Verb verb, long boundMs, Reply then) {
        final boolean[] done = {false};
        final Runnable bound = () -> {
            if (done[0]) return;
            done[0] = true;
            if (chain == c) then.on(null);
        };
        c.pending = bound;
        sched.postDelayed(bound, boundMs);
        Reply once = data -> sched.post(() -> {
            if (done[0]) return;
            done[0] = true;
            sched.remove(bound);
            if (chain == c) then.on(data);
        });
        try {
            handoff.send(verb, c.callId, once);
        } catch (RuntimeException e) {
            Log.w(RelayConnectionService.TAG, "hand-off not sent: " + e.getClass().getSimpleName());
            once.on(null);
        }
    }

    /** Ends {@code c}: nothing it scheduled runs, and no reply to it acts. */
    private void stop(Chain c) {
        if (chain != c) return;
        chain = null;
        Runnable p = c.pending;
        c.pending = null;
        if (p != null) sched.remove(p);
    }

    // ===== the device's doors =====

    /** The main Handler and elapsedRealtime. */
    public static Scheduler mainScheduler() {
        final Handler h = new Handler(Looper.getMainLooper());
        return new Scheduler() {
            @Override public long now() { return SystemClock.elapsedRealtime(); }
            @Override public void post(Runnable r) { h.post(r); }
            @Override public void postDelayed(Runnable r, long delayMs) { h.postDelayed(r, delayMs); }
            @Override public void remove(Runnable r) { h.removeCallbacks(r); }
        };
    }

    /** RelayConnectionService's doors and its ring race. */
    public static Doors service() {
        return new Doors() {
            @Override public RingRace.State stateOf(String callId) { return RelayConnectionService.RACE.stateOf(callId); }
            @Override public void won(String callId) { RelayConnectionService.won(callId); }
            @Override public void taken(String callId) { RelayConnectionService.taken(callId); }
            @Override public void cancel(String callId) { RelayConnectionService.cancel(callId); }
            @Override public void ended(String callId) { RelayConnectionService.ended(callId); }
        };
    }
}
