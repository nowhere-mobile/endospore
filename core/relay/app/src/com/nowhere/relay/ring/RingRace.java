package com.nowhere.relay.ring;

import java.util.HashMap;
import java.util.Iterator;
import java.util.LinkedHashSet;
import java.util.Map;

/**
 * The ring's state on phone B (docs/call-relay.md 5.1, 8.4; NWP-20261217-13). Pure java.lang / java.util: the Android
 * side (RelayConnectionService, RelayConnection) feeds every event through here on its main thread, and does exactly
 * what the returned {@link Step} says. Nothing here is written to disk, and nothing here logs.
 *
 * <pre>
 *   RINGING --localAccept--> ACCEPT_SENT --won--> ACTIVE --localHangup--> ENDED (tells phone A to end, 5.4)
 *   ACTIVE --remoteEnd--> ENDED                   (phone A says the call ended: REMOTE, sends nothing back, 5.4)
 *   RINGING | ACCEPT_SENT --taken--> TAKEN        (another phone won: ANSWERED_ELSEWHERE)
 *   RINGING | ACCEPT_SENT --cancel--> CANCELLED   (the far end hung up, or phone A answered: CANCELED)
 *   RINGING --localDecline--> DECLINED            (this phone stops ringing; it sends NOTHING, 5.1)
 *   any live state --release--> ENDED             (a local failure: no Telecom connection, no signal door)
 * </pre>
 *
 * A second ring with the same call id is ignored. A cancel that arrives before its ring is remembered for
 * {@link #CANCEL_MEMORY_MS}, so the late ring never rings. One ring at a time: a ring for another call while one rings,
 * waits for phone A or is active is refused (8.4).
 */
public final class RingRace {

    /** Monotonic milliseconds (SystemClock.elapsedRealtime on the device; a fake in tests). */
    public interface Clock { long now(); }

    public enum State { IDLE, RINGING, ACCEPT_SENT, ACTIVE, TAKEN, CANCELLED, DECLINED, ENDED }

    /** What the caller does to the screen and the Telecom connection. */
    public enum Action { SHOW, SEND_ACCEPT, ACTIVATE, DISCONNECT, REFUSE, NONE }

    /** What, if anything, this phone sends to phone A. */
    public enum Signal { NONE, ACCEPT, END }

    /** Why the connection ends; the Android side maps each to a DisconnectCause code. */
    public enum Cause { NONE, ANSWERED_ELSEWHERE, CANCELED, REJECTED, LOCAL, REMOTE, ERROR }

    /** One transition's result. */
    public static final class Step {
        public final State state;
        public final Action action;
        public final Signal signal;
        public final Cause cause;

        Step(State state, Action action, Signal signal, Cause cause) {
            this.state = state; this.action = action; this.signal = signal; this.cause = cause;
        }

        @Override public String toString() { return state + "/" + action + "/" + signal + "/" + cause; }
    }

    /** How long a cancel that arrived before its ring keeps that ring from ringing. */
    public static final long CANCEL_MEMORY_MS = 120_000L;
    /** How many admitted call ids are remembered, so a repeated ring is ignored. */
    static final int SEEN_MAX = 256;

    private final Clock clock;
    private String current;               // the call this phone rang for last; null before the first
    private State state = State.IDLE;     // that call's state
    private final LinkedHashSet<String> seen = new LinkedHashSet<>();
    private final Map<String, Long> earlyCancels = new HashMap<>();   // call id -> deadline (clock ms)

    public RingRace(Clock clock) {
        if (clock == null) throw new IllegalArgumentException("clock");
        this.clock = clock;
    }

    /** The state of {@code callId}: IDLE unless it is the call this phone rang for last. */
    public synchronized State stateOf(String callId) {
        return callId != null && callId.equals(current) ? state : State.IDLE;
    }

    /** True while a call rings, waits for phone A or is active. */
    public synchronized boolean busy() { return live(state); }

    /** A ring arrived for {@code callId}. */
    public synchronized Step ring(String callId) {
        if (callId == null || callId.isEmpty()) return nothing();
        long now = clock.now();
        prune(now);
        if (seen.contains(callId)) return nothing();
        if (earlyCancels.containsKey(callId)) return nothing();
        if (live(state)) return new Step(state, Action.REFUSE, Signal.NONE, Cause.NONE);
        remember(callId);
        current = callId;
        state = State.RINGING;
        return new Step(state, Action.SHOW, Signal.NONE, Cause.NONE);
    }

    /** The person on this phone tapped Answer. */
    public synchronized Step localAccept(String callId) {
        if (!isCurrent(callId) || state != State.RINGING) return nothing();
        state = State.ACCEPT_SENT;
        return new Step(state, Action.SEND_ACCEPT, Signal.ACCEPT, Cause.NONE);
    }

    /** Phone A confirms that this phone's accept won. */
    public synchronized Step won(String callId) {
        if (!isCurrent(callId) || state != State.ACCEPT_SENT) return nothing();
        state = State.ACTIVE;
        return new Step(state, Action.ACTIVATE, Signal.NONE, Cause.NONE);
    }

    /** Phone A says another phone won. */
    public synchronized Step taken(String callId) {
        if (!isCurrent(callId) || (state != State.RINGING && state != State.ACCEPT_SENT)) return nothing();
        state = State.TAKEN;
        return new Step(state, Action.DISCONNECT, Signal.NONE, Cause.ANSWERED_ELSEWHERE);
    }

    /** The far end hung up, or the call was answered at phone A. Before its ring, it is remembered. */
    public synchronized Step cancel(String callId) {
        if (callId == null || callId.isEmpty()) return nothing();
        long now = clock.now();
        prune(now);
        if (isCurrent(callId)) {
            if (state != State.RINGING && state != State.ACCEPT_SENT) return nothing();
            state = State.CANCELLED;
            return new Step(state, Action.DISCONNECT, Signal.NONE, Cause.CANCELED);
        }
        if (!seen.contains(callId)) earlyCancels.put(callId, now + CANCEL_MEMORY_MS);
        return nothing();
    }

    /** The person on this phone tapped Decline: this phone stops ringing, every other phone rings on (5.1). */
    public synchronized Step localDecline(String callId) {
        if (!isCurrent(callId) || state != State.RINGING) return nothing();
        state = State.DECLINED;
        return new Step(state, Action.DISCONNECT, Signal.NONE, Cause.REJECTED);
    }

    /** The person on this phone hung up an active call: phone A ends the carrier call (5.4). */
    public synchronized Step localHangup(String callId) {
        if (!isCurrent(callId) || state != State.ACTIVE) return nothing();
        state = State.ENDED;
        return new Step(state, Action.DISCONNECT, Signal.END, Cause.LOCAL);
    }

    /**
     * Phone A says the active call ended: the far end hung up, or phone A lost the path (5.4, 5.6; NWP-20261221-03).
     * Only an active call ends here; a ring is ended by {@link #cancel}. Nothing is sent back to phone A.
     */
    public synchronized Step remoteEnd(String callId) {
        if (!isCurrent(callId) || state != State.ACTIVE) return nothing();
        state = State.ENDED;
        return new Step(state, Action.DISCONNECT, Signal.NONE, Cause.REMOTE);
    }

    /** A local failure ended the call (Telecom refused it, or no signal door is installed). Sends nothing. */
    public synchronized Step release(String callId) {
        if (!isCurrent(callId) || !live(state)) return nothing();
        state = State.ENDED;
        return new Step(state, Action.DISCONNECT, Signal.NONE, Cause.ERROR);
    }

    private boolean isCurrent(String callId) { return callId != null && callId.equals(current); }

    private static boolean live(State s) {
        return s == State.RINGING || s == State.ACCEPT_SENT || s == State.ACTIVE;
    }

    private Step nothing() { return new Step(state, Action.NONE, Signal.NONE, Cause.NONE); }

    private void remember(String callId) {
        seen.add(callId);
        Iterator<String> it = seen.iterator();
        while (seen.size() > SEEN_MAX && it.hasNext()) { it.next(); it.remove(); }
    }

    private void prune(long now) {
        earlyCancels.values().removeIf(deadline -> now >= deadline);
    }
}
