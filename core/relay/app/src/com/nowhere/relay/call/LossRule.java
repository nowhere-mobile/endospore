package com.nowhere.relay.call;

/**
 * The 15 s loss rule (docs/call-relay.md 5.6): when no media has arrived for {@link #LOSS_MILLIS}, the call is lost.
 * Phone A then ends the carrier call; phone B ends with {@link PhoneBCall.EndReason#LOST}. Each phone keeps its own
 * rule, so a phone ends the call even when the far end's ENDED cannot cross the path.
 *
 * <p>Only inbound media resets the rule: a control event, an outbound frame or a tick never does. The rule starts
 * no timer and no thread: the owner asks {@link #expired} on each tick.
 */
public final class LossRule {

    /** A monotonic clock in milliseconds (the Android implementation gives SystemClock.elapsedRealtime). */
    public interface Clock {
        long nowMillis();
    }

    /** No inbound media for this long and the call is lost (5.6). */
    public static final long LOSS_MILLIS = 15_000L;

    private final Clock clock;
    private boolean started;
    private long lastMedia;

    public LossRule(Clock clock) {
        if (clock == null) throw new IllegalArgumentException("clock");
        this.clock = clock;
    }

    /** Starts the rule when the call becomes active, as if media had just arrived. */
    void start() {
        started = true;
        lastMedia = clock.nowMillis();
    }

    /** Inbound media arrived: the rule starts again from now. */
    void media() {
        if (started) lastMedia = clock.nowMillis();
    }

    /** True when the rule has started and no inbound media has arrived for LOSS_MILLIS or more. */
    boolean expired() {
        return started && clock.nowMillis() - lastMedia >= LOSS_MILLIS;
    }
}
