package com.nowhere.relay.call;

/**
 * Phone A's side of one relayed call: the phone that holds the SIM (docs/call-relay.md 5.1, 5.4, 5.6, 6.4).
 *
 * <p>Phone A answers the carrier call only when a phone B accepts (5.1). Then, in this order (6.4 as amended by R0,
 * section 14): the carrier call is answered and MODE_CALL_SCREENING is asked for, and the call stays STARTING. The
 * request's outcome is not trusted: each tick reads the mode back. When it reads MODE_CALL_SCREENING, the microphone
 * is muted BEFORE the downlink record and the uplink track start, so the room never reaches the call, and the call is
 * ACTIVE. When it has not read MODE_CALL_SCREENING {@link #READBACK_MILLIS} after the accept, the carrier call is hung
 * up and phone B gets ENDED(UNAVAILABLE), because a connected call with phone A's earpiece live plays the far end's
 * voice into a room phone A cannot see. The mode counts as asked for from the request on, so the end restores it
 * whatever the read showed.
 *
 * <p>The watch: every tick of an ACTIVE call reads the mode before anything else, and any value but
 * MODE_CALL_SCREENING (or a read that throws) ends the call with UNAVAILABLE at once.
 *
 * <p>The end of the call undoes it in this order: the streams stop, the carrier leg goes, the mode is restored and
 * only then is the microphone unmuted. Until the carrier confirms that the leg has ended, the microphone stays muted
 * and the mode stays set, even when the hang-up is slow: phone A's earpiece and microphone are never switched back on
 * by themselves (5.6). The end completes on {@link #onCarrierEnded} or on the first {@link #tick} that finds the leg
 * ended.
 *
 * <p>A leg that is not up is not ended: the answer can still be pending (see {@link CarrierLeg}). So an answered leg
 * is always hung up at the end, connected or not, and a pending leg that connects after the hang-up is hung up again.
 * A pending leg never ends an active call; the loss rule and the carrier's own end still do.
 *
 * <p>Threading: every method runs on one execution lane (the adapter posts the link's events, the carrier's
 * callbacks and the ticks to it). The class starts no thread and no timer. State changes come before outgoing calls,
 * because a link can call back at once. Nothing here logs a number, a frame or a digit.
 */
public final class PhoneACall {

    public enum State { WAITING, STARTING, ACTIVE, STOPPING, ENDED }

    /** R0's read point (section 14): no MODE_CALL_SCREENING read this long after the accept ends the call. */
    static final long READBACK_MILLIS = 300L;

    private final CallAudio audio;
    private final CarrierLeg carrier;
    private final MediaLink link;
    private final LossRule loss;
    private final LossRule.Clock clock;

    private State state = State.WAITING;
    private PhoneBCall.EndReason reason;
    private boolean answered;
    private boolean carrierGone;
    private boolean hungUpConnected;
    private boolean modeSet;
    private boolean micMuted;
    private boolean streams;
    private boolean remoteMuted;
    private boolean frameThisTick;
    private long acceptedAt;

    private final CallAudio.FrameSink downlink = new CallAudio.FrameSink() {
        @Override public void onFrame(byte[] frame) {
            if (state != State.ACTIVE || frame == null) return;
            try {
                link.send(frame);
            } catch (RuntimeException e) {
                // The path is gone; the loss rule ends the call.
            }
        }
    };

    public PhoneACall(CallAudio audio, CarrierLeg carrier, MediaLink link, LossRule.Clock clock) {
        if (audio == null || carrier == null || link == null) throw new IllegalArgumentException("null part");
        this.audio = audio;
        this.carrier = carrier;
        this.link = link;
        this.loss = new LossRule(clock);
        this.clock = clock;
    }

    public State state() {
        return state;
    }

    /** The first reason the call ended for; null until it ends. */
    public PhoneBCall.EndReason reason() {
        return reason;
    }

    /** True for the digits a carrier call takes as keypad tones: 0-9, *, # and A-D. */
    static boolean dtmfDigit(char d) {
        return (d >= '0' && d <= '9') || d == '*' || d == '#' || (d >= 'A' && d <= 'D');
    }

    /**
     * ACCEPTED: the ring arbitration chose this phone B. Only the first accept, in WAITING, starts the call: it answers
     * the carrier call and asks for MODE_CALL_SCREENING. Nothing is muted and no stream starts until a tick reads the
     * mode back.
     */
    public void onAccepted() {
        if (state != State.WAITING) return;
        state = State.STARTING;
        acceptedAt = clock.nowMillis();
        try {
            answered = true;
            carrier.answer();
            if (state != State.STARTING) return;
            modeSet = true;
            audio.requestScreeningMode();
        } catch (RuntimeException e) {
            end(PhoneBCall.EndReason.UNAVAILABLE);
        }
    }

    // STARTING: the mode read back. MODE_CALL_SCREENING starts the call; anything else, once READBACK_MILLIS have
    // passed since the accept, ends it.
    private void readBack() {
        if (screening()) { startStreams(); return; }
        if (clock.nowMillis() - acceptedAt >= READBACK_MILLIS) end(PhoneBCall.EndReason.UNAVAILABLE);
    }

    // The microphone is muted before the downlink record and the uplink track start (6.4).
    private void startStreams() {
        try {
            micMuted = true;
            audio.muteMic(true);
            if (state != State.STARTING) return;
            streams = true;
            audio.startDownlink(downlink);
            audio.startUplink();
            if (state != State.STARTING) return;
            state = State.ACTIVE;
            loss.start();
        } catch (RuntimeException e) {
            end(PhoneBCall.EndReason.UNAVAILABLE);
        }
    }

    /** A frame of phone B's audio. Injected unchanged unless phone B is muted; any frame is media for the loss rule. */
    public void onFrame(byte[] frame) {
        if (state != State.ACTIVE || frame == null) return;
        loss.media();
        if (remoteMuted) return;
        frameThisTick = true;
        try {
            audio.inject(frame);
        } catch (RuntimeException e) {
            end(PhoneBCall.EndReason.UNAVAILABLE);
        }
    }

    /** MUTE: phone A injects silence until UNMUTE. */
    public void onMute() {
        if (!controlArrived()) return;
        remoteMuted = true;
        silence();
    }

    /** UNMUTE: phone B's frames are injected again; nothing received while muted is replayed. */
    public void onUnmute() {
        if (!controlArrived()) return;
        remoteMuted = false;
    }

    /**
     * DTMF: a valid digit is played into the connected carrier call and stopped; any other character is dropped, and
     * so is a digit while the answer is still pending.
     */
    public void onDtmf(char digit) {
        if (!controlArrived() || !dtmfDigit(digit) || !upQuietly()) return;
        try {
            carrier.playDtmf(digit);
            carrier.stopDtmf();
        } catch (RuntimeException e) {
            // A tone that did not play does not end the call.
        }
    }

    /** HANGUP from phone B: phone A ends the carrier call. Before an accept it is ignored: the call still rings. */
    public void onHangUp() {
        if (state == State.STARTING || state == State.ACTIVE) end(PhoneBCall.EndReason.HUNG_UP);
    }

    /** The carrier call has ended (the far end hung up, or the hang-up phone A asked for has landed). */
    public void onCarrierEnded() {
        carrierGone = true;
        if (state == State.STOPPING) {
            finishIfDown();
        } else if (state == State.STARTING || state == State.ACTIVE) {
            end(PhoneBCall.EndReason.FAR_END);
        }
    }

    /**
     * The playout tick, once per media interval (20 ms). In STARTING, reads the mode back (see the class comment). In
     * ACTIVE, ends the call when the mode is not MODE_CALL_SCREENING (read first), when the audio side died, when the
     * carrier leg is ended or when the loss rule expired; else injects silence when no usable frame arrived since the
     * last tick, so a gap is silence and never a stale frame (5.6). In STOPPING, completes the end once the carrier
     * leg has ended.
     */
    public void tick() {
        if (state == State.STOPPING) { finishIfDown(); return; }
        if (state == State.STARTING) { readBack(); return; }
        if (state != State.ACTIVE) return;
        if (!screening()) { end(PhoneBCall.EndReason.UNAVAILABLE); return; }
        if (!aliveQuietly()) { end(PhoneBCall.EndReason.UNAVAILABLE); return; }
        if (legEnded()) { end(PhoneBCall.EndReason.FAR_END); return; }
        if (loss.expired()) { end(PhoneBCall.EndReason.LOST); return; }
        if (remoteMuted || !frameThisTick) silence();
        frameThisTick = false;
    }

    // A control event from phone B: true when the call is active. A control event is not media: it never resets
    // the loss rule.
    private boolean controlArrived() {
        return state == State.ACTIVE;
    }

    private void silence() {
        try {
            audio.injectSilence();
        } catch (RuntimeException e) {
            end(PhoneBCall.EndReason.UNAVAILABLE);
        }
    }

    // The first reason stays. Order: the streams stop, the carrier leg is asked to go, phone B is told, and the mode
    // and the microphone are given back only once the leg has ended. An answered leg is hung up whether or not it is
    // up yet: the hang-up also cancels a pending answer.
    private void end(PhoneBCall.EndReason why) {
        if (state == State.STOPPING || state == State.ENDED) return;
        state = State.STOPPING;
        reason = why;
        if (streams) {
            try {
                audio.stopAll();
            } catch (RuntimeException e) {
                // A dead audio side has nothing left to stop.
            }
        }
        if (answered && !legEnded()) {
            hungUpConnected = upQuietly();
            hangUpQuietly();
        }
        if (why != PhoneBCall.EndReason.HUNG_UP) {
            try {
                link.sendEnded(why);
            } catch (RuntimeException e) {
                // Phone B's own loss rule ends its side.
            }
        }
        finishIfDown();
    }

    // Completes the end once the carrier leg has ended; never gives the microphone back before that. A pending leg
    // that connects after the hang-up is hung up once more, because the first hang-up may not have reached it.
    private void finishIfDown() {
        if (state != State.STOPPING) return;
        if (!legEnded()) {
            if (!hungUpConnected && upQuietly()) {
                hungUpConnected = true;
                hangUpQuietly();
            }
            return;
        }
        state = State.ENDED;
        if (modeSet) {
            try {
                audio.restoreMode();
            } catch (RuntimeException e) {
                // The mode's death handler restores it when the audio side died.
            }
        }
        if (micMuted) {
            try {
                audio.muteMic(false);
            } catch (RuntimeException e) {
                // As above.
            }
        }
        try {
            link.close();
        } catch (RuntimeException e) {
            // Closing a gone path changes nothing.
        }
    }

    private void hangUpQuietly() {
        try {
            carrier.hangUp();
        } catch (RuntimeException e) {
            // The leg is checked again on every tick and on onCarrierEnded.
        }
    }

    // The carrier's end callback, or ended(). A leg whose state cannot be read has not ended: the microphone stays
    // muted.
    private boolean legEnded() {
        if (carrierGone) return true;
        try {
            return carrier.ended();
        } catch (RuntimeException e) {
            return false;
        }
    }

    // A leg whose state cannot be read counts as up: it is hung up again, and no tone is lost to a pending answer.
    private boolean upQuietly() {
        try {
            return carrier.up();
        } catch (RuntimeException e) {
            return true;
        }
    }

    // The mode read now. A read that throws counts as a mode that left MODE_CALL_SCREENING.
    private boolean screening() {
        try {
            return audio.mode() == CallAudio.MODE_CALL_SCREENING;
        } catch (RuntimeException e) {
            return false;
        }
    }

    private boolean aliveQuietly() {
        try {
            return audio.alive();
        } catch (RuntimeException e) {
            return false;
        }
    }
}
