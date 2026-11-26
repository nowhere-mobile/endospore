package com.nowhere.relay.call;

/**
 * Phone B's side of one relayed call: the phone that rang and won (docs/call-relay.md 5.1, 5.4, 5.6, 6.5).
 *
 * <p>After the win the call is ACTIVE. Mute replaces the microphone's frames with zero-filled frames, sent on every
 * {@link #tick}, and sends MUTE and UNMUTE once per change: a muted call still carries media, so the loss rule never
 * ends a healthy muted call. A keypad digit (0-9, *, #, A-D) is sent as DTMF. Hang-up sends HANGUP and ends the call.
 * ENDED from phone A, or no media from phone A for 15 s (5.6), ends it too.
 *
 * <p>The end reason is an enum. The in-call screen (R6, call-relay.md 14) maps it to words: this package holds no
 * display string. Threading is as in {@link PhoneACall}: one execution lane, no thread, no timer. Nothing here logs a
 * number, a frame or a digit.
 */
public final class PhoneBCall {

    public enum State { WAITING, ACTIVE, ENDED }

    /** Why the call ended. HUNG_UP: phone B hung up. FAR_END: the far end hung up. UNAVAILABLE: phone A could not
     *  carry the call (no audio mode keeps its earpiece out, or its audio side died). LOST: no media for 15 s. */
    public enum EndReason { HUNG_UP, FAR_END, UNAVAILABLE, LOST }

    private final MediaLink link;
    private final CallAudio.FrameSink speaker;
    private final LossRule loss;
    private final int silenceLength;

    private State state = State.WAITING;
    private EndReason reason;
    private boolean muted;

    /**
     * @param silenceTemplate a frame of the link's size; only its length is used, as the size of the zero-filled
     *     frames sent while muted. The package chooses no codec and no sample rate.
     */
    public PhoneBCall(MediaLink link, CallAudio.FrameSink speaker, LossRule.Clock clock, byte[] silenceTemplate) {
        if (link == null || speaker == null) throw new IllegalArgumentException("null part");
        if (silenceTemplate == null || silenceTemplate.length == 0) throw new IllegalArgumentException("silence");
        this.link = link;
        this.speaker = speaker;
        this.loss = new LossRule(clock);
        this.silenceLength = silenceTemplate.length;
    }

    public State state() {
        return state;
    }

    /** The first reason the call ended for; null until it ends. */
    public EndReason reason() {
        return reason;
    }

    public boolean muted() {
        return muted;
    }

    /** This phone won the ring: the call is ACTIVE, then phone A is told ACCEPTED. */
    public void accept() {
        if (state != State.WAITING) return;
        state = State.ACTIVE;
        loss.start();
        try {
            link.sendControl(MediaLink.Control.ACCEPTED);
        } catch (RuntimeException e) {
            // Phone A never answers; the loss rule ends this side.
        }
    }

    /** A frame of the far end's voice from phone A: played unchanged; it is media for the loss rule. */
    public void onFrame(byte[] frame) {
        if (state != State.ACTIVE || frame == null) return;
        loss.media();
        speaker.onFrame(frame);
    }

    /** A frame from phone B's microphone: sent unchanged unless muted. */
    public void micFrame(byte[] frame) {
        if (state != State.ACTIVE || muted || frame == null) return;
        sendQuietly(frame);
    }

    /** Mute (true) or unmute (false); MUTE or UNMUTE is sent once per change. */
    public void setMuted(boolean mute) {
        if (state != State.ACTIVE || mute == muted) return;
        muted = mute;
        try {
            link.sendControl(mute ? MediaLink.Control.MUTE : MediaLink.Control.UNMUTE);
        } catch (RuntimeException e) {
            // The muted side still sends silence frames, never the microphone.
        }
    }

    /** A keypad digit: sent as DTMF when it is one a carrier call takes; any other character is dropped. */
    public void keypad(char digit) {
        if (state != State.ACTIVE || !PhoneACall.dtmfDigit(digit)) return;
        try {
            link.sendDtmf(digit);
        } catch (RuntimeException e) {
            // A digit that did not cross does not end the call.
        }
    }

    /** Phone B hangs up: HANGUP is sent, and the call ends with HUNG_UP even when the send fails. */
    public void hangUp() {
        if (state == State.ENDED) return;
        boolean wasActive = state == State.ACTIVE;
        state = State.ENDED;
        reason = EndReason.HUNG_UP;
        if (wasActive) {
            try {
                link.sendControl(MediaLink.Control.HANGUP);
            } catch (RuntimeException e) {
                // Phone A's loss rule ends its side.
            }
        }
        closeQuietly();
    }

    /** ENDED from phone A, with its reason. */
    public void onEnded(EndReason why) {
        end(why == null ? EndReason.FAR_END : why);
    }

    /** The media tick, once per media interval (20 ms): ends the call on loss, else sends a silence frame if muted. */
    public void tick() {
        if (state != State.ACTIVE) return;
        if (loss.expired()) { end(EndReason.LOST); return; }
        if (muted) sendQuietly(new byte[silenceLength]);
    }

    private void sendQuietly(byte[] frame) {
        try {
            link.send(frame);
        } catch (RuntimeException e) {
            // The path is gone; the loss rule ends the call.
        }
    }

    private void end(EndReason why) {
        if (state == State.ENDED) return;
        state = State.ENDED;
        reason = why;
        closeQuietly();
    }

    private void closeQuietly() {
        try {
            link.close();
        } catch (RuntimeException e) {
            // Closing a gone path changes nothing.
        }
    }
}
